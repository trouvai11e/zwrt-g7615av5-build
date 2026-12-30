# AGENTS.md

本文件面向后续接手、维护或安全审核本仓库的 AI Agent（及人类协作者），集中记录项目目标、架构约定、不可突破的防变砖/安全红线、自动化验证清单与常见维护流程。

---

## 1. 项目概览与设计决策

- **目标硬件**：中兴 **ZTE ZXHN G7615AV5**（SoC `ZX279133` 双核 A53、512 MiB DDR、256 MiB SPI-NAND、1×2.5G `lan1` + 3×1G `lan2~lan4`、MT7916 Wi-Fi 6）。
- **上游基线**：官方主线 [`fxfall/ZWRT`](https://github.com/fxfall/ZWRT) 的 **`next`** 分支（不使用第三方魔改 `ZWRT-Mod`，因为本项目定位为纯净稳定的二级代理路由，不需要 FTTR 迷你 OLT / RoomPON / 实验性 BootWeb）。
- **部署场景**：接在家庭主路由或光猫之后的**二级路由**：
  - `lan1`（2.5G）作 DHCP WAN 接上级网络；
  - `LAN2~LAN4` 供 PC 有线直连；
  - 机身 MT7916 Wi-Fi 6 供手机无线连接；
  - 通过 **Prism + 离线预置 `trouvai11e/sing-box-zte`（BTTL SEC 硬件加解密，无 UPX 精简版）** 导入用户自建的 sing-box v1.14 JSON 配置，配合 `MetaCubeXD` 面板与 `.srs` 规则集，实现局域网设备零配置科学上网。
- **目标仓库与可见性**：`trouvai11e/zwrt-g7615av5-build`，按 **Public 公开仓库** 标准设计和脱敏（无限免费 GitHub Actions + 支持 `fwupdate` 匿名在线更新）。

---

## 2. 目录结构与运行时启动顺序

| 路径 | 职责 |
| :--- | :--- |
| `.github/workflows/build-zwrt.yml` | 手动触发（`workflow_dispatch`）的云编译流水线：清理磁盘 → 安装依赖 → 无 blob 克隆（`--filter=blob:none`，确保 `getver.sh` 产出真实单调 `r<count>-<hash>` 修订号）`fxfall/ZWRT` → 恢复 `ccache`/`dl` → 安装 feeds → 合入 `.config` 与 `files/` → 离线拉取并校验 `trouvai11e/sing-box-zte` 核心、`MetaCubeXD` 面板与 `.srs` 规则集 → 下载源码并编译 → 生成标准与 `fwupdate` 修订号后缀双镜像并发布 GitHub Release |
| `configs/g7615av5.config` | OpenWrt/ZWRT 最小化配置片段（含 `zte_g7615av5`、`INITRAMFS`、`CCACHE`、`luci-app-prism`、`kmod-npu-tun`、`zx-sec-ctl`、`luci-app-zte-sqm`、`luci-app-zte-ops`、`luci-app-fwupdate`、`luci-app-ttyd`、`luci-app-wol`、`luci-app-filemanager`、`htop`、`iperf3`、`luci-theme-argon` 及对应中文语言包） |
| `files/etc/modules.d/mt7915e` | `kmodloader` 模块加载参数，固化 `mt7915e zte_woe_en=0` |
| `files/etc/modprobe.d/99-zwrt-mt7915e.conf` | `modprobe` 侧同步固化 `options mt7915e zte_woe_en=0` |
| `files/etc/uci-defaults/99z-trouvai11e-defaults` | 首次持久化开机初始化脚本（在 `30_luci-theme-argon`、`99-zx279133-theme` 等内置脚本之后执行，通过 `system.@system[0].trouvai11e_defaults=1` 保证保留配置升级时不覆盖用户自定义配置）：主机名 `Trouvai11e`、时区 `Asia/Shanghai`、LAN `192.168.10.1/24`、`lan1` DHCP WAN、关闭假 IPv6/ULA、默认 `Argon` 主题、`fwupdate` 指向本仓库、Prism 默认 `singbox` + `metacubexd` + `trouvai11e/sing-box-zte`、`mt7915e` 模块参数持续兜底 |
| `files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init` | 无线硬件探测后执行的**一次性**初始化脚本（在 `09-zte-mt76-mac` 和 `10-wifi-detect` 之后运行）：配置 `CN`、`WPA2-PSK`、5G `HE80`/ch36、2.4G `HE20`/ch6、`he_bss_color_enabled=0`、`ZWRT-2.4G`/`ZWRT-5G` + `12345678`（保留配置升级时仅在 `he_bss_color_enabled` 未设置时补写一次，不覆盖用户显式配置） |
| `flash-kit/flash_g7615av5.bat` | Windows（CRLF）一键备份原厂 `mtd0~mtd5` + 防误刷校验 + `sysupgrade -n` + 复制 `bootcmd` 脚本 |
| `flash-kit/flash_g7615av5.sh` | macOS / Linux（LF）同等功能一键脚本 |
| `flash-kit/README.md` | G7615AV5 专属 TTL 刷机 SOP、防变砖红线与原厂 U-Boot 恢复参考 |
| `.gitattributes` | 强制 Linux/OpenWrt 脚本为 LF，Windows `.bat` 为 CRLF |

---

## 3. 不可突破的安全与防变砖红线（审核必查）

任何 PR、修改或 AI 接手维护，都**必须逐条核验以下 7 条红线**，违反任意一条视为阻塞级缺陷：

1. **闪存分区偏移红线（防变砖）**
   - G7615AV5 的 `kernel` 偏移**必须为 `0x01700000`**（长度 `0x1000000` / 16 MiB），`ubi` 必须为 **`mtd7`**（起始 `0x02700000`，217 MiB）。
   - **严禁**出现 `0x00700000`（那是 F7005MV3 的偏移，会直接覆写 G7615AV5 的 `wlan` 校准分区）。
   - `mtd0`~`mtd5`（前 23 MiB：u-boot / others / parameter tags / wlan / usercfg / middle）必须只读备份、严禁擦写。
   - `flash-kit` 脚本在执行 `ubiformat` 和 `sysupgrade` 之前，**必须**完成 `mtd7="ubi"` 校验且确认 6 个备份文件均存在且 `>= 1048576` 字节。

2. **Initramfs 内存引导隔离红线**
   - `files/etc/uci-defaults/99z-trouvai11e-defaults` 与 `files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init` 开头**必须保留**：
     ```sh
     grep -qs ' / overlay ' /proc/mounts || exit 0
     ```
   - 否则 `initramfs.itb` 内存引导阶段也会改 IP 到 `192.168.10.1` 并把 `lan1` 挪去 WAN，直接导致 `flash-kit` 无法连接 `192.168.1.1` 完成备份和刷机。
   - `configs/g7615av5.config` 必须保持 `CONFIG_TARGET_ROOTFS_INITRAMFS=y`，工作流必须校验 `initramfs.itb` 和 `squashfs-sysupgrade.bin` 两者同时产出。

3. **无线初始化幂等性（保留配置升级安全）**
   - `95-trouvai11e-wifi-init` 必须通过 UCI 标记（`custom_wifi_init_applied=1`）保证仅在首次刷机时执行一次，且仅当 SSID 仍为空或默认占位值（`OpenWrt`/`ZWRT*`）时才写入默认 SSID/密码，绝不可覆盖用户在 `sysupgrade` 保留配置后自定义的 Wi-Fi 凭据。
   - 该脚本内必须使用 `mkdir` 原子锁目录避免多 radio（2.4G + 5G）并发 hotplug 竞态写坏 `/etc/config/wireless`。

4. **公开仓库零隐私红线**
   - 严禁提交真实 Wi-Fi 密码、代理订阅 URL、节点密钥、GitHub PAT、设备 MAC/SN 或 `backup/*.bin` 分区备份。
   - 仅允许使用明显占位的初始 Wi-Fi 密码（`12345678`），并在文档和刷机脚本输出中明确提醒用户首次登录改密。

5. **Wi-Fi 稳定性约定（WOE 与 BSS Color）**
   - 除非确认上游 `fxfall/ZWRT` 已在 G7615AV5 二级路由场景彻底修复 `#255` / `#297`（MT7916 WOE 丢包/假死），否则必须保持 `mt7915e zte_woe_en=0`（三处同步：`modules.d/mt7915e`、`modprobe.d/99-zwrt-mt7915e.conf`、`99z-trouvai11e-defaults` 兜底）。
   - 在 `fxfall/ZWRT` 合入 OpenWrt 主线 `hostapd` CCA 状态机修复补丁（`177`/`178`）前，保持 `wireless.<radio>.he_bss_color_enabled=0`，避免邻居 Wi-Fi 6 撞色触发 CCA 倒计时卡死导致 `hostapd: Cannot set beacons during CCA period` 每 6 秒刷屏。
   - 不要在 `uci-defaults` 中开启 `firewall.@defaults[0].flow_offloading_hw=1`（与 ZTE ZFP v4 冲突）。

6. **Prism 离线核心来源与架构校验**
   - 工作流预打包的 `sing-box` 核心**必须**来自自维护仓库 `trouvai11e/sing-box-zte`（支持中兴 BTTL SEC 硬件加解密与 NPU TUN v2，无 UPX 精简版），且必须通过 SHA-256 校验与 `file ... | grep -q 'ARM aarch64'` 验证架构正确。
   - 不要替换为上游普通 `SagerNet/sing-box`，否则会丧失 BTTL SEC 硬件加解密与 NPU TUN v2 加速。
   - `scripts/bundle-prism.sh` 校验 MetaCubeXD 和 `klzgrad/naiveproxy` 官方 OpenWrt aarch64_generic 静态包（严禁改回 `aarch64_cortex-a53-static`：`ZX279133` 无 ARMv8 `FEAT_AES`，Clang `-mcpu=cortex-a53` 会触发 `SIGILL`）。备用服务默认启用，仅在配置 HTTPS 上游后监听 `127.0.0.1:10808`。仓库内的 `naive_backup` 必须留空上游。
   - 保留配置升级只替换默认托管的 sing-box。保留用户 JSON、订阅、启用状态和自定义路径。

7. **CI 下载缓存防误删与行尾规范**
   - `build-zwrt.yml` 在 `make download` 前清理 `dl/go-mod-cache`，清理不完整下载文件时**必须带 `-maxdepth 1 -type f`**，严禁递归删除 `dl/` 内小于 1KB 的文件（否则开启 `tailscale` 等 Go 包时必炸）。
   - `files/**`、`*.sh`、`configs/**`、`.github/workflows/*.yml` 必须为 **LF**；`flash-kit/*.bat` 必须为 **CRLF**（UTF-8 无 BOM + `chcp 65001`）。

---

## 4. AI 审核与本地静态校验清单

后续 AI 在修改代码或做 Code Review 时，请在仓库根目录执行以下检查：

```bash
# 1. POSIX sh / Bash 语法检查
sh -n files/etc/uci-defaults/99z-trouvai11e-defaults
sh -n files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init
bash -n flash-kit/flash_g7615av5.sh

# 2. 若环境装有 shellcheck，检查潜在脚本问题
command -v shellcheck >/dev/null && shellcheck -s sh files/etc/uci-defaults/* files/etc/hotplug.d/ieee80211/* && shellcheck flash-kit/flash_g7615av5.sh || true

# 3. YAML 语法校验（Python PyYAML）
python3 -c "import yaml; yaml.safe_load(open('.github/workflows/build-zwrt.yml')); print('YAML OK')"

# 4. 行尾符与可执行权限检查
file files/etc/uci-defaults/* files/etc/hotplug.d/ieee80211/* flash-kit/flash_g7615av5.sh flash-kit/flash_g7615av5.bat
# 预期：Linux/OpenWrt 脚本均不含 CRLF；flash_g7615av5.bat 含 CRLF

# 5. 红线关键字快速审计（排除文档中的警示说明，仅检查代码/配置/脚本/工作流）
grep -rn '0x00700000' configs/ files/ flash-kit/*.bat flash-kit/*.sh .github/ && echo "FAIL: found wrong F7005MV3 offset!" && exit 1 || echo "OK: no wrong offset"
grep -q "grep -qs ' / overlay ' /proc/mounts || exit 0" files/etc/uci-defaults/99z-trouvai11e-defaults
grep -q "grep -qs ' / overlay ' /proc/mounts || exit 0" files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init
grep -q 'zte_woe_en=0' files/etc/modules.d/mt7915e
grep -q 'zte_woe_en=0' files/etc/modprobe.d/99-zwrt-mt7915e.conf
grep -q "repo='trouvai11e/zwrt-g7615av5-build'" files/etc/uci-defaults/99z-trouvai11e-defaults
grep -q "singbox_github_repo='trouvai11e/sing-box-zte'" files/etc/uci-defaults/99z-trouvai11e-defaults
grep -q "ui_type='metacubexd'" files/etc/uci-defaults/99z-trouvai11e-defaults
grep -qx "[[:space:]]*option proxy ''" files/etc/config/naive_backup
grep -q 'openwrt-aarch64_generic-static' scripts/bundle-prism.sh
sh -n files/etc/uci-defaults/99z-prism-core
sh -n files/etc/init.d/naive-backup
bash -n scripts/bundle-prism.sh
PYTHONDONTWRITEBYTECODE=1 python3 -m py_compile scripts/patch-prism-naive-bridge.py scripts/check-naive-isa.py scripts/smoke-test-naive.py
bash tests/upgrade.sh
bash tests/naive-backup.sh
bash tests/naive-isa.sh
bash tests/naive-smoke.sh
bash tests/naive-bridge-patch.sh
```

### 上游一致性核对（修改软件包或 CI 失败时使用）
当新增插件或遇到 `make defconfig` / 编译失败时，可用 `gh api` 直接核对上游：
- 查 `fxfall/ZWRT` 的 `feeds.conf.default` 获取精确的 `packages` / `luci` feed commit；
- 核对目标包及其 `po/zh_Hans` 是否真实存在于上游（例如 `luci-app-prism` 本身内置中文，**没有** `luci-i18n-prism-zh-cn`；`fxfall/luci` 内含 `luci-theme-argon`，但**没有** `luci-app-argon-config`）；
- 查看失败的 Actions 日志：`gh run list -R trouvai11e/zwrt-g7615av5-build --limit 5` 与 `gh run view <run-id> --log-failed | tail -200`。

---

## 5. 常见维护任务指引

- **新增/移除插件**：编辑 `configs/g7615av5.config`，先验证上游包名与中文包是否存在，再同步更新 `README.md` 与 `build-zwrt.yml` 中的 `Key resolved config symbols` 检查和 Release 说明。
- **修改默认网络/主机名/Wi-Fi**：同步修改 `files/etc/uci-defaults/99z-trouvai11e-defaults`、`files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init`、`flash-kit/flash_g7615av5.*`、`flash-kit/README.md`、`README.md` 与 `build-zwrt.yml` Release 正文，避免文档与固件行为漂移。
- **如果未来用户改用单臂旁路由 / 主光猫模式**：需成套调整 `99z-trouvai11e-defaults` 的 `br-lan` 成员、`wan` 接口、DHCP 开关与 IPv6 配置，并在 `README.md` 与 `AGENTS.md` 中更新拓扑说明。
