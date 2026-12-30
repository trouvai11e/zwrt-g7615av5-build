# zwrt-g7615av5-build

面向 **中兴 ZTE ZXHN G7615AV5（ZX279133）** 的 [ZWRT（ImmortalWrt）](https://github.com/fxfall/ZWRT) 自动云编译与刷机仓库。  
专为 **二级路由科学上网（PC 有线直连 + 手机连 Wi-Fi 6，导入自建 sing-box JSON 配置即用）** 场景定制，基于官方主线 `fxfall/ZWRT (next)`，内置离线 Prism 硬件加速核心（自维护 `trouvai11e/sing-box-zte`）与双平台一键备份刷机工具包。

> 本仓库为 Public 公开仓库，仓库内**不包含**任何个人订阅链接、节点密钥或真实密码。

---

## 一、成品固件默认状态一览

*(以下个性化配置仅在正式刷机后的持久化系统中生效，首次 TTL 引导 `initramfs.itb` 内存版时仍保持原版 `192.168.1.1`，不影响刷机流程)*

| 项目 | 默认值 | 说明 |
| :--- | :--- | :--- |
| **上游基线** | `fxfall/ZWRT` (`next`) | 官方开源主线（ZFP v4 NPU 硬件转发 + BTTL SEC 硬件加解密） |
| **管理地址** | `http://192.168.10.1` | 避开三大运营商光猫默认 `192.168.1.1` 及常见主路由网段 |
| **登录凭据** | `root` / 初始无密码 | 首次登录后请立即在 `系统 → 管理权` 设置密码 |
| **主机名 / 时区** | `Trouvai11e` / `Asia/Shanghai` | 默认中文界面，默认主题 **`Argon`**（保留原生 Design 可随时切换） |
| **网口分工** | `2.5G 口 (lan1)` = WAN<br>`LAN2~LAN4` = LAN | `lan1` 通过 DHCP 接上级主路由或光猫；PC 插千兆口自动上网 |
| **IPv6 策略** | 关闭假 ULA IPv6 | 移除 `wan6` 与 LAN RA/DHCPv6/NDP，避免国内 App 访问黑洞卡顿 |
| **Wi-Fi 6** | `ZWRT-2.4G` / `ZWRT-5G`<br>初始密码 `12345678` | 默认开启、纯 `WPA2-PSK`、`CN`、5G `HE80` / 2.4G `HE20`、固化 `zte_woe_en=0` 与 `he_bss_color_enabled=0` 避坑；**请第一时间改密**（保留配置升级不覆盖自定义修改） |
| **科学上网** | `Prism`（默认关闭） | 编译期离线预打包自维护 **`trouvai11e/sing-box-zte`** 硬件加解密内核（无 UPX 精简版） + 精简 **`MetaCubeXD`**（`http://192.168.10.1:9090/ui/`，默认使用当前设备地址和控制端口） + **`geoip-cn.srs` / `geosite-cn.srs`**，导入 sing-box JSON 配置并勾选启用即可 |
| **预装工具** | `ZTE SQM`、`ZTE Ops`、`fwupdate`、`ttyd`、`WOL`、`FileManager`、`htop`、`iperf3`、`NaiveProxy`、`Argon` | 硬件流控、NPU 只读诊断与硬件流量统计、在线一键升级（指向本仓库）、网页终端、网络唤醒、网页文件管理、排障测速工具、NaiveProxy 本机备用出口、美观主题 |

---

## 二、仓库结构

```text
.
├── .github/workflows/
│   └── build-zwrt.yml               # GitHub Actions 手动一键云编译 + 发布 Release
├── configs/
│   └── g7615av5.config              # G7615AV5 机型与精简插件配置（预留可选包注释）
├── scripts/
│   ├── bundle-prism.sh              # 下载并校验核心、面板、规则和备用客户端
│   ├── check-naive-isa.py           # 校验 NaiveProxy 无无条件 AES/CRC32 指令（防 SIGILL）
│   ├── patch-prism-naive-bridge.py  # 为上游 Prism 注入原生 naive 出站自动桥接
│   └── smoke-test-naive.py          # 核对连接归属并逐端口验证 SOCKS5 握手（Linux 使用 /proc，其他系统需 lsof）
├── examples/anytls-naive.json       # 主备出站与手动选择器示例
├── tests/
│   ├── naive-backup.sh              # 校验 naive-backup 服务头与重载清理
│   ├── naive-bridge-patch.sh        # 校验桥接实例均转发 procd stdout/stderr 日志
│   ├── naive-bridge.sh              # 校验原生 naive 出站自动桥接
│   ├── naive-isa.sh                 # 校验 check-naive-isa.py 拒绝非法 AES/CRC32 样本
│   ├── naive-smoke.sh               # 校验 smoke-test-naive.py 握手、端口占用与回收
│   └── upgrade.sh                   # 模拟保留配置升级
├── files/
│   ├── lib/upgrade/keep.d/naive-backup
│   ├── usr/libexec/prism/
│   │   └── naive-bridge.uc          # 自动将原生 naive 出站桥接到本机 /usr/bin/naive
│   └── etc/
│       ├── config/naive_backup           # 空白的本地上游配置
│       ├── init.d/naive-backup           # procd 管理的 NaiveProxy 客户端
│       ├── hotplug.d/ieee80211/
│       │   └── 95-trouvai11e-wifi-init   # 首次开机 Wi-Fi 6 稳定初始化（仅执行一次）
│       ├── modprobe.d/
│       │   └── 99-zwrt-mt7915e.conf      # 禁用 MT7916 WOE 卸载，防二级路由断流
│       ├── modules.d/
│       │   └── mt7915e                   # kmodloader 启动参数兜底 zte_woe_en=0
│       └── uci-defaults/
│           ├── 99z-prism-core            # 更新默认托管的 sing-box
│           └── 99z-trouvai11e-defaults   # 二级路由网络、主题、Prism、fwupdate 默认值
├── flash-kit/
│   ├── flash_g7615av5.bat           # Windows 一键备份原厂 mtd0~mtd5 + 刷机脚本
│   ├── flash_g7615av5.sh            # macOS / Linux 一键备份原厂 + 刷机脚本
│   └── README.md                    # G7615AV5 TTL 刷机全流程 SOP 与回退指南
├── AGENTS.md                        # 供后续 AI 接手、维护与安全审核的项目规范
└── README.md                        # 本说明文档
```

---

## 三、如何云编译固件（GitHub Actions）

1. 打开 GitHub 仓库的 **`Actions`** 标签页。
2. 左侧选中 **`Build ZWRT Firmware (G7615AV5)`** → 点击右侧 **`Run workflow`**。
3. 保持默认参数即可（默认开启 `ccache` 缓存加速；首次编译约 60~90 分钟，后续约 20~35 分钟）。
4. 编译完成后，会自动在 **`Releases`** 页面发布包含以下文件的镜像与工具包：
   - `zwrt-zte-zx279133-zte_g7615av5-initramfs.itb`（首次 TTL 内存引导包）
   - `zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin`（正式持久化固件 / 首次一键刷机与网页手动升级包）
   - `zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade-r<修订号>-<短哈希>.bin`（供 `fwupdate` 插件在线自动比对与一键升级识别的同内容镜像）
   - `flash_g7615av5.bat` / `flash_g7615av5.sh` / `flash-kit-README.md`
   - `SHA256SUMS.txt` 与 `.manifest` 软件包清单

> 注：本仓库已公开，直接使用 GitHub Actions 免费额度并支持 `fwupdate` 匿名在线更新；如果你 Fork 到自己的账号下使用，建议同样保持 Public 可见性。

---

## 四、首次刷机与后续升级

- **首次从原厂系统刷入（需 3.3V USB-TTL）**：请严格按照 [`flash-kit/README.md`](flash-kit/README.md) 的五阶段步骤操作，切勿套用其他型号偏移（G7615AV5 必须为 `0x01700000`）。
- **日常升级新版本**：
  - 直接在 LuCI 的 `系统 → 固件升级 (fwupdate)` 检测并一键升级；
  - 或在 Releases 下载新版 `*-squashfs-sysupgrade.bin`，进入 `系统 → 备份与升级` 刷写即可。

### 从已安装的 ZWRT 保留配置升级

先备份配置并核对 `SHA256SUMS.txt`。使用本机型的 `squashfs-sysupgrade.bin`，勾选「保留配置」，不要运行首次刷机脚本。备份包含订阅和密码，请妥善保管。

升级保留当前内核选择、启用状态、订阅、配置文件和面板设置。默认托管的 `/etc/prism/core/sing-box` 随固件内置版本更新，自定义路径不变。已在用 sing-box 的设备无需重新导入 JSON。使用 Mihomo 的设备可在「基本设置」手动切换，再到「配置文件」选择 JSON 并校验。切回前请确认原核心和配置仍然存在。

从 Prism 打开 MetaCubeXD，默认地址为 `http://192.168.10.1:9090/ui/`。请设置控制密钥，只允许可信局域网访问。若面板打不开，在「路由与地理库」检查「启用配置参数覆写」，也可以运行 `uci -q get prism.config.override_enable`。值为 `1` 或未设置时由 Prism 生成控制接口。值为 `0` 时检查原 JSON 的 `experimental.clash_api.external_controller`、`secret` 和 `external_ui`，内置面板位于 `/etc/prism/ui`。升级不会改写原 JSON。

### AnyTLS 主用，NaiveProxy 手动备用（及原生 `type: "naive"` 自动桥接）

固件内置官方 OpenWrt `aarch64_generic` 静态 `/usr/bin/naive` 客户端（因 `ZX279133` 无 ARMv8 `FEAT_AES` 扩展，不能使用 Clang `-mcpu=cortex-a53` 编译的 `cortex-a53` 变体），提供两种使用方式：

- **自动桥接（订阅/JSON 中直接包含 `type: "naive"`）**：当 `sing-box` 核心未编译 `with_naive_outbound` 时，Prism 会在校验和启动阶段自动调用 `naive-bridge.uc`，将原生 `type: "naive"` 出站桥接为本机 `127.0.0.1:10810+` 的 `socks` 出站，并由 procd 托管对应的 `/usr/bin/naive` 进程（最多 4 组、50 端口），不会再报 `naive outbound is not included in this build`；上游域名也会自动加入 `fakeip_filter` 直连解析，避免开启 `local_dns_hijack` 时回环。
- **独立凭据模式（`/etc/config/naive_backup`）**：服务默认启用，未填上游时不监听端口。凭据只在路由器填写，和 sing-box 的 JSON 分开保存：

1. SSH 登录路由器，使用 `vi /etc/config/naive_backup` 编辑下列配置。把示例地址换成你的 NaiveProxy HTTPS 服务端，用户名和密码中的特殊字符须做 URL 百分号编码。不要把真实地址写进仓库或命令历史。

   ```uci
   config naive 'main'
       option enabled '1'
       option proxy 'https://USER:PASSWORD@naive.example.invalid:443'
   ```

2. 在路由器执行以下命令，确认仅监听 `127.0.0.1:10808`。以后开机自动启动。要停用，可把 `enabled` 设为 `0` 并重启或重载该服务（会同时清理 `/var/run/naive-backup.json`）。

   ```sh
   chmod 600 /etc/config/naive_backup
   /etc/init.d/naive-backup restart
   /etc/init.d/naive-backup status
   netstat -lnt | grep ':10808'
   ```

3. 参考 [JSON 示例](examples/anytls-naive.json)，复用已有 AnyTLS 出站，把本机 `socks` 出站加入现有 `selector`，默认选 AnyTLS。没有选择器时，添加示例中的 `PROXY`，让需要代理的 TCP 规则指向它。标签必须与现有配置一致。示例中的域名和密码都是占位符，请勿直接覆盖现有配置。合并规则时，请将已有的国内直连规则（如 `geosite-cn` / `geoip-cn` / `domain_suffix: ["cn", "china"]`）保持在 `network: "udp"` 规则之前。使用自动订阅时请在订阅源同步这些改动。
4. 在 Prism 校验并应用配置。打开 MetaCubeXD 的「代理 → PROXY」，点选 NaiveProxy，恢复时点回 AnyTLS。示例保留已有连接，切换后请用新连接测试。

备用链路为 `sing-box → SOCKS5 127.0.0.1:10808 → NaiveProxy → HTTPS 服务端`，不依赖 AnyTLS。本机服务离线时 `socks` 出站仍能通过配置检查，但选中后无法转发。请确保备用服务器的域名解析和连接不依赖主线路。

本机 SOCKS 备用出口只处理 TCP。示例在规则模式下将 `.cn`/`.china` 走直连、其余 UDP 留在 AnyTLS，合并时保留已有直连和 DNS 规则。主线路故障时，依赖该线路的 UDP 仍会中断。全局代理模式可能优先匹配选择器。需要回退时切回 AnyTLS 并恢复备份的 JSON。

---

## 五、自定义配置指南

- **增删插件**：编辑 [`configs/g7615av5.config`](configs/g7615av5.config)（里面已注释预留了 `tailscale`（含 LuCI 界面）、`luci-app-zte-iptv`、`luci-app-ksmbd` 与 USB 文件系统自动挂载等可选包，取消注释后重新触发编译即可）。
- **修改默认 IP / 主机名 / Wi-Fi 预设**：分别修改 [`files/etc/uci-defaults/99z-trouvai11e-defaults`](files/etc/uci-defaults/99z-trouvai11e-defaults) 与 [`files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init`](files/etc/hotplug.d/ieee80211/95-trouvai11e-wifi-init)。

---

## 六、关键避坑清单

1. **更新核心**请使用 LuCI 的「服务 → Prism → 运行诊断」，确认目标为 sing-box，仓库为 `trouvai11e/sing-box-zte`。MetaCubeXD 通过 Clash API 切换节点，不能替代 Prism 的核心维护功能。
2. **为何禁用 Wi-Fi WOE (`zte_woe_en=0`)**：对应上游 ZWRT `#255` / `#297` 已知问题——G7615AV5 在二级路由场景开启 MT7916 WOE 易出现无线丢包假死；关闭 WOE 不影响有线 NPU 硬件转发与 BTTL SEC 加速。
3. **为何禁用 Wi-Fi 6 BSS Color (`he_bss_color_enabled=0`)**：上游 `fxfall/ZWRT` 当前 `hostapd`（`2025-08-26`）尚未合入 OpenWrt 主线的 CCA 状态机修复补丁，邻居同频 Wi-Fi 6 撞色时易触发 CCA 倒计时卡死并导致系统日志每 6 秒刷屏 `Cannot set beacons during CCA period`；关闭后不影响 802.11ax / HE80 满速协商。
4. **防火墙不要开启 `flow_offloading_hw`**：ZWRT 已自带中兴专用 ZFP v4 NPU 硬件加速，再叠加通用软件/硬件流卸载反而会导致无线掉线或代理异常。
5. **需要切回 Mihomo 内核时**：可在 `服务 → Prism → 基本设置` 中将转发引擎内核切换为 `mihomo`，按需下载对应核心并导入 Clash YAML 订阅。

---

## 致谢

- 上游固件源码：[fxfall/ZWRT](https://github.com/fxfall/ZWRT)
- 自动化构建与避坑方案参考：[oxkearss/my-zwrt-build](https://github.com/oxkearss/my-zwrt-build)
- 硬件加速核心与面板规则：[trouvai11e/sing-box-zte](https://github.com/trouvai11e/sing-box-zte) / [v62p7w24s9-pixel/sing-box-zte](https://github.com/v62p7w24s9-pixel/sing-box-zte) / [MetaCubeXD](https://github.com/MetaCubeX/metacubexd) / [NaiveProxy](https://github.com/klzgrad/naiveproxy) / [sing-geoip](https://github.com/SagerNet/sing-geoip) / [sing-geosite](https://github.com/SagerNet/sing-geosite)
