# ss01 —— 亚瑟 AX1800 Pro 的 fork 侧改动（不碰上游源码）

这个目录和仓库根目录的 `files/` 是本 fork 唯一的自有内容。目的：**上游同步零冲突**。

- 上游源码（`target/`、`package/`、`config/`、`feeds.conf.default`）一行未改；
- 修复全部走 OpenWrt 自带的两条机制：
  1. `ss01/files/` 由 `01-apply-overlay.sh` 在构建时复制到 `TOPDIR/files`，
     buildroot 会 `prepare_rootfs($(TARGET_DIR),$(TOPDIR)/files)` 整棵覆盖进镜像，
     同名文件直接盖掉上游（注意：仓库根的 `files/` 在上游 `.gitignore` 里，不能直接放）；
  2. `ss01/*.sh|py` —— CI 里四个 `==== SS01-FIX ====` 标记的步骤调用它们。
- `.github/workflows/build-ax1800pro.yml` 是 fork 自有文件（上游没有），
  新增内容全部夹在 `# ==== SS01-FIX BEGIN/END ====` 之间，同步上游时若被覆盖，
  按标记把那 4 段贴回去即可。

## 脚本清单

| 位置 | 作用 | 解决什么 |
| --- | --- | --- |
| `ss01/files/sbin/firstboot` | 覆盖上游同名脚本；`/overlay` 已挂时改写 `/overlay/.reset` | 恢复出厂设置静默失效（`df -k /` 在 overlayfs 上取错尺寸，RESET 标记写到 ext4 数据区） |
| `ss01/files/etc/init.d/wifi-default` | 射频就绪后补默认 SSID / psk2 / 国家码并打开射频，只补出厂原样的段，跑一次 | 无线默认关闭（`mac80211.uc` 里 `disabled='${defaults ? 0 : 1}'`，本机 board 没设 `ucidef_set_wireless`） |
| `ss01/files/etc/uci-defaults/99_ss01_defaults` | 首次开机启用 `wifi-default` / `usb-kmodrepo` 并启动 wifi | rcS 的 S* 列表先展开，新建链接当轮不跑 |
| `ss01/01-apply-overlay.sh` | 把 `ss01/files/` 复制成 `TOPDIR/files` 并自检（文件、可执行位、语法、机制是否在） | 编译前就失败，不等到 90 分钟后 |
| `ss01/02-kernel-full.sh` | 追加 `CONFIG_ALL_KMODS=y` + `CONFIG_KERNEL_*`（cgroup / namespace / seccomp / BTF / BPF）后 `make defconfig`，逐项核对落地 | 全量内核特性 + 全量 kmod |
| `ss01/03-kmod-allmods.py` | 用 `tmp/.packageinfo` 量覆盖率，容器/代理 34 项硬依赖缺一即失败 | 防止 defconfig 静默丢包 |
| `ss01/files/usr/libexec/kmodrepo-scan.sh` | 扫已挂载盘上的 `kmods/*.apk`，登记成本地 apk 源；登记后 `apk update` 验证，失败立刻撤销 | U 盘离线 kmod 仓 |
| `ss01/files/etc/init.d/usb-kmodrepo` | 开机兜底扫一次（`START=96`，延迟 8s） | 插着盘开机也能挂上 |
| `ss01/files/etc/hotplug.d/block/90-usb-kmodrepo` | U 盘插拔时重新登记 / 撤销 | 热插拔 |
| `ss01/04-collect-kmods.sh` | 收集 `packages/*.apk` 打 `kmod-full.zip`，并 `unsquashfs` 反查两个修复是否真进镜像 | 产物可验证，不是只改了仓库 |

## U 盘 kmod 离线仓

把 `kmod-full.zip` 解压到 U 盘根目录的 `kmods/`（或者手动解压到 `/overlay/kmodrepo/packages`），
插上后会自动登记成本地 apk 源：

```sh
apk update
apk add --allow-untrusted kmod-fs-btrfs      # 本地包不是用镜像里的 key 签的
```

登记失败（包损坏 / 路径不对）会自动撤销源并重新 `apk update`，不会把 `apk` 用坏。

## 无线默认值

| 项目 | 默认 |
| --- | --- |
| SSID | `iStoreOS-XXXX` / `iStoreOS-XXXX-5G`（MAC 后四位） |
| 加密 / 密码 | `psk2` / `12345678` |
| 国家码 | `CN` |

首次开机到出无线约 20–60 秒（ath11k 固件加载 + CALDATA）；5G 首次还有一次 DFS 空口检测。
