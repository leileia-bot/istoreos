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


# 铺装完整性：复制是 cp -a，理论上不会丢；但丢了就等于修复凭空消失，必须逐个对哈希
MAP=$(mktemp)
( cd "$SRC" && find . -type f | sed 's|^\./||' | sort ) > "$MAP"
NFILE=$(wc -l < "$MAP")
EXPECT=$(printf '%s\n' \
	etc/hotplug.d/block/90-usb-kmodrepo \
	etc/init.d/usb-kmodrepo \
	etc/init.d/wifi-default \
	etc/uci-defaults/99_ss01_defaults \
	sbin/firstboot \
	usr/libexec/kmodrepo-scan.sh | sort)
if [ "$(cat "$MAP")" = "$EXPECT" ]; then
	ok "overlay 源文件清单 = 固定 $NFILE 个路径（多/少/改名都失败）"
else
	bad "overlay 源文件清单不符（期望固定 6 个路径）"
	diff <(printf '%s\n' "$EXPECT") "$MAP" | head -10
fi

while IFS= read -r f; do
	[ -n "$f" ] || continue
	[ -f "files/$f" ] || { bad "files/$f 不存在（复制丢失）"; continue; }
	s1=$(sha256sum "$SRC/$f" | cut -d' ' -f1)
	s2=$(sha256sum "files/$f" | cut -d' ' -f1)
	[ "$s1" = "$s2" ] || bad "files/$f 与源码哈希不一致"
	m1=$(stat -c %a "$SRC/$f")
	m2=$(stat -c %a "files/$f")
	[ "$m1" = "$m2" ] || bad "files/$f 权限 $m2 ≠ 源码 $m1"
	grep -q $'\r' "files/$f" && bad "files/$f 含 CRLF（路由器上 sh 会报错）"
done < "$MAP"
rm -f "$MAP"
ok "铺装完整性：$NFILE 个文件哈希/权限一致、无 CRLF"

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
check_script files/etc/init.d/usb-kmodrepo "/etc/rc.common"
check_script files/etc/uci-defaults/99_ss01_defaults "/bin/sh"
check_script files/usr/libexec/kmodrepo-scan.sh "/bin/sh"
check_script files/etc/hotplug.d/block/90-usb-kmodrepo "/bin/sh"

# 关键内容粘性检查：防止以后有人把修复逻辑删掉却没人发现
grep -q '/overlay/.reset' files/sbin/firstboot || bad "firstboot 里没有 /overlay/.reset 逻辑"
grep -q "WIFI_SSID_PREFIX" files/etc/init.d/wifi-default || bad "wifi-default 里没有 SSID 默认值逻辑"
grep -q "50-usb-kmods.list" files/usr/libexec/kmodrepo-scan.sh || bad "kmodrepo-scan.sh 里没有 repositories.d 列表逻辑"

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
say "overlay 自检通过：$NFILE 个脚本就位（哈希一致），将覆盖 /sbin/firstboot 并新增无线/ U 盘源钩子"
