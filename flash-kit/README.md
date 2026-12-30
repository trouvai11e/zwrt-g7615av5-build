# ZTE ZXHN G7615AV5 标准 TTL 刷机 SOP

> [!CAUTION]
> - **仅限中兴 ZTE ZXHN G7615AV5（`ZX279133`）使用**，严禁用于 G7611V2、F7005MV3、E2633 或其他型号！
> - **严禁套用 F7005MV3 的 `0x00700000` 偏移！** G7615AV5 的 `kernel` 起点为 **`0x01700000`**，前 23 MiB（`mtd0`~`mtd5`）均为原厂只读保护区（含 U-Boot、MAC/SN、`wlan` Wi-Fi 与光校准参数），误写会永久摧毁校准数据。

---

## 一、准备工作与文件清单

### 硬件准备
- 中兴 **G7615AV5** 光猫 + 电源 + 网线 1 根
- 3.3V **CH340 USB-TTL**（跳线帽插在 `3.3V` 和 `VCC`）+ 3 根母对公杜邦线
- macOS / Linux 笔记本如无自带网口，另备 USB-C 转有线网卡

### 文件下载（从本仓库 [Releases](https://github.com/trouvai11e/zwrt-g7615av5-build/releases/latest) 获取）
1. `zwrt-zte-zx279133-zte_g7615av5-initramfs.itb`（内存引导版，仅用于首次启动与备份）
2. `zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin`（正式持久化固件）
3. `flash_g7615av5.bat`（Windows）或 `flash_g7615av5.sh`（macOS / Linux）

> **目录要求**：将以上 3 个文件放入**纯英文、无空格的根目录文件夹**（例如 Windows `E:\zwrt\`，macOS/Linux `~/zwrt/`），不要放桌面或中文路径下。

### TTL 串口线序（免焊开孔）
拆开外壳后，找到黑色散热板右侧小窗内的 4 个竖排孔（**4 个黄色网口朝上，从上往下数**）：
- 第 1 孔（圆孔）：`GND` → 接 CH340 `GND`
- 第 2 孔（圆孔）：`RXD` → 接 CH340 `TXD`
- 第 3 孔（圆孔）：`TXD` → 接 CH340 `RXD`
- 第 4 孔（方孔，`VCC`）：**悬空不接！严禁接线！**
- 注意避开旁边细白尾纤，插针不要碰触黑色散热金属板。

---

## 二、阶段 1｜配置电脑网络与串口/TFTP（光猫保持断电）

### 通用网络设置（Win / Mac / Linux 都要做）
1. **关闭电脑 Wi-Fi**，并**临时关闭系统防火墙**（避免 `192.168.1.1` 与家中光猫冲突，及防火墙拦截 TFTP UDP 69 端口）。
2. 网线直连电脑与光猫的**千兆口（LAN2~LAN4 任意一个，刷机阶段先别插 2.5G 口）**。
3. 将电脑有线网卡 IPv4 设为静态 IP：
   - IP 地址：`192.168.1.100`
   - 子网掩码：`255.255.255.0`
   - 默认网关：`192.168.1.1`

### Windows 端（使用 MobaXterm）
1. 插入 CH340 USB-TTL，在 **设备管理器 → 端口 (COM 和 LPT)** 记下 `USB-SERIAL CH340 (COMx)`。
2. 打开绿色版 **MobaXterm Home Edition (Portable)**，新建 **Serial** 会话：选 `COMx`、波特率 **`115200`**、流控 **`None`**。
3. 启动内置 TFTP：顶部 **Servers → TFTP server**，根目录选 `E:\zwrt` → **先点 `▶` 启动服务，再点 `OK`**。

### macOS / Linux 端
1. 插入 CH340，终端执行 `ls /dev/cu.usb*`（macOS）或 `ls /dev/ttyUSB*`（Linux）记下串口设备路径。
2. 终端连接串口（退出快捷键 `Ctrl+A` → `K` → `Y`）：
   ```bash
   screen /dev/cu.usbserial-xxx 115200
   ```
3. 新开一个终端窗口启动 TFTP（macOS 示例）：
   ```bash
   sudo cp ~/zwrt/zwrt-zte-zx279133-zte_g7615av5-initramfs.itb /private/tftpboot/
   sudo chmod 644 /private/tftpboot/zwrt-zte-zx279133-zte_g7615av5-initramfs.itb
   sudo launchctl load -F /System/Library/LaunchDaemons/tftp.plist
   ```

---

## 三、阶段 2｜进 U-Boot 引导内存版（`initramfs`）

1. 确认光猫**断电**，接好 `GND / RXD / TXD` 3 根线（最底方孔 `VCC` 留空）。
2. 插上电源，**通电瞬间在串口窗口连续狂按回车**，直到出现 `=>` 提示符。
3. 建议先敲一遍 `printenv` 和 `mtd list` 截图留档原厂环境。
4. 依次输入下面 **5 行命令**并回车（**本阶段严禁执行 `saveenv`！**）：
   ```text
   setenv ipaddr 192.168.1.1
   setenv serverip 192.168.1.100
   setenv initrd_high 0x8f800000
   tftpboot 0x88000000 zwrt-zte-zx279133-zte_g7615av5-initramfs.itb
   bootm 0x88000000#config-1
   ```
5. 看到满屏 `#` 进度条并显示 `done` 后开始跑码；约 30 秒后轻敲回车出现 `root@ZWRT:/#`（此时内存版管理 IP 为 `192.168.1.1`），即进入下一阶段。

*(注：内存版完全在 DDR 中运行，不改动闪存；如果此步出问题，直接断电重启即可无损回到原厂系统。)*

---

## 四、阶段 3｜运行一键脚本（备份原厂分区 + 刷入正式固件）

**保持光猫通电、网线与串口窗口不动**，运行刷机脚本：
- **Windows**：双击 `flash_g7615av5.bat`
- **macOS / Linux**：
  ```bash
  chmod +x flash_g7615av5.sh && ./flash_g7615av5.sh
  ```

脚本会自动完成以下安全流程：
1. 清理旧的 `192.168.1.1` SSH 主机指纹；
2. 校验 `/proc/mtd` 中 `mtd7` 是否确为 `ubi`（防止误刷其他机型）；
3. 自动备份 6 个只读原厂分区（`mtd0`~`mtd5`）到 `backup/G7615AV5_<MAC>/`，并逐一校验每个文件 ≥ 1 MiB；
4. 上传正式版 `.bin` 固件、格式化 `mtd7`，执行 `sysupgrade -n` 刷写并触发重启；
5. 自动把下一阶段的 `bootcmd` 复制到剪贴板。

---

## 五、阶段 4｜二次拦进 U-Boot，固化启动命令

1. 脚本提示「固件刷写已触发」后，**立刻切回串口窗口**，在重启出现启动日志瞬间**再次狂按回车**，停在 `=>` 提示符。
2. 粘贴剪贴板中的命令并逐行敲完以下 4 条（请先通过 `mtd list` 确认设备名为 `spi-nand0`）：
   ```text
   setenv bootcmd 'mtd read spi-nand0 0x88000000 0x1700000 0x1000000; bootm 0x88000000#config-1'
   printenv bootcmd
   saveenv
   reset
   ```
   *(若你的 U-Boot 也希望同步写入标准 `mtdparts`，可参照 `fxfall/ZWRT` 官方文档设置 `mtdparts` 后用 `mtd read kernel 0x88000000; bootm 0x88000000#config-1`，两者读取偏移完全等价。)*
3. 确认 `printenv bootcmd` 回显准确、`saveenv` 提示成功、`reset` 正常重启后，即可**安全拔掉 TTL 串口线**并装回外壳。

---

## 六、阶段 5｜还原电脑网络、接线并开启 Prism 科学上网

1. **还原电脑设置**：将电脑有线网卡 IPv4 改回 **自动获取 IP（DHCP）**，重新开启防火墙与 Wi-Fi（macOS 如有开启 `tftpd`，运行 `sudo launchctl unload -w /System/Library/LaunchDaemons/tftp.plist` 关闭）。
2. **调整网线接法**：
   - 上级主路由或光猫过来的网线 → 插 **2.5G 口（`lan1`）**
   - PC 网线 → 插 **千兆口（`LAN2~LAN4`）**
   - 手机 → 连接 Wi-Fi **`ZWRT-5G`** 或 **`ZWRT-2.4G`**（初始密码 `12345678`）
3. **首次登录必做**：
   - 浏览器打开 **`http://192.168.10.1`**（用户名 `root`，初始无密码，默认 Argon 主题，主机名 `Trouvai11e`）。
   - **第一时间设置后台登录密码**（`系统 → 管理权`），并**修改默认 Wi-Fi 密码**（`网络 → 无线`）。
4. **导入你的 sing-box JSON 配置并开启科学上网**：
   - 进入 **`服务 → Prism → 配置文件`**，上传或粘贴你的 sing-box v1.14 JSON 配置（或填写 JSON 订阅链接并更新）。
   - 回到 **`服务 → Prism → 基本设置`**，勾选 **启用** 并保存应用。
   - 此时插在 `LAN2~LAN4` 的 PC 和连上 Wi-Fi 的手机都无需任何额外配置，自动走中兴 NPU + BTTL SEC 硬件加速分流。

> [!TIP]
> - 在 MetaCubeXD 的「代理」页切换节点。请从 **服务 → Prism → 运行诊断** 更新 `trouvai11e/sing-box-zte`。NaiveProxy 备用服务默认启用，需先在路由器配置 HTTPS 上游。详见[主备配置说明](https://github.com/trouvai11e/zwrt-g7615av5-build#anytls-主用naiveproxy-手动备用)。
> - **若需使用机场 Clash YAML 订阅**：可在 `服务 → Prism → 基本设置` 中将转发引擎切换回 `mihomo`，按需下载对应核心。

---

## 附录：原厂 U-Boot 环境变量还原参考

若未覆盖原厂分区时误改了环境变量，或在恢复原厂备份后需要还原原厂引导，可在 U-Boot `=>` 下执行（源自 `fxfall/ZWRT`）：

```text
setenv fdt_high 84000000
setenv mtdids 'nand0=spi-nand0'
setenv mtdparts 'mtdparts=spi-nand0:256m@0x0(whole flash),3m@0x0(u-boot),2m@0x300000(others),2m@0x500000(parameter tags),2m@0x700000(wlan),8m@0x900000(usercfg),6m@0x1100000(middle),48m@0x1700000(kernel1),48m@0x4700000(kernel2),44m@0x7700000(osgi1),44m@0xa300000(osgi2),49m@0xcf00000(plugin_data),48m@0x1700000(rootfs1),48m@0x4700000(rootfs2),'
setenv bootargs 'console=ttyAMA0,115200n8  patch=9ff70000 earlyprintk=pl011,0x10d0d000 swiotlb=128 vid=104 pcie_pme=nomsi root=/dev/mtdblock12 ro rootfstype=jffs2 mem=512M; '
setenv bootcmd 'zxboot'
saveenv
reset
```
