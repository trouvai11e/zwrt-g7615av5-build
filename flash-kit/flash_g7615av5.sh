#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

FW_FILE=""
for candidate in \
    "zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin" \
    "immortalwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin"; do
    if [[ -f "$candidate" ]]; then
        FW_FILE="$candidate"
        break
    fi
done
if [[ -z "$FW_FILE" ]]; then
    shopt -s nullglob
    rev_candidates=( *zte_g7615av5-squashfs-sysupgrade-r*.bin )
    shopt -u nullglob
    if [[ "${#rev_candidates[@]}" -gt 0 ]]; then
        FW_FILE="${rev_candidates[0]}"
    fi
fi

UBOOT_CMD="setenv bootcmd 'mtd read spi-nand0 0x88000000 0x1700000 0x1000000; bootm 0x88000000#config-1'"

echo "============================================================"
echo "  ZTE ZXHN G7615AV5 一键备份与刷机脚本 (macOS / Linux)"
echo "============================================================"
echo

if [[ -z "$FW_FILE" ]]; then
    echo "[错误] 当前目录下找不到正式固件:"
    echo "       zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin"
    echo "请把本脚本和 .bin 固件放在同一个纯英文目录后再运行。"
    exit 1
fi

echo "[信息] 检测到正式固件: $FW_FILE"

mkdir -p "${HOME}/.ssh"
SSH_OPTS=(-o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="${HOME}/.ssh/known_hosts")
SCP_OPTS=()
if ! scp -O 2>&1 | grep -Eqi 'unknown option|illegal option'; then
    SCP_OPTS=(-O)
fi

echo "[1/5] 清理旧的 192.168.1.1 SSH 主机指纹..."
ssh-keygen -R 192.168.1.1 >/dev/null 2>&1 || true

echo "[2/5] 检测内存版连接状态并核对 mtd7=ubi 分区..."
if ! ssh "${SSH_OPTS[@]}" root@192.168.1.1 "grep -q '^mtd7:.*\"ubi\"' /proc/mtd"; then
    echo "[错误] 无法通过 SSH 连上 192.168.1.1，或设备不是 G7615AV5（mtd7 不是 ubi）。"
    echo "请确认："
    echo "  1. 已用 initramfs.itb 启动到内存版；"
    echo "  2. 网线接在光猫千兆口 LAN2~LAN4（刷机阶段暂勿插 2.5G 口）；"
    echo "  3. 已关闭电脑 Wi-Fi，且有线网卡 IP 已设为 192.168.1.100 / 255.255.255.0。"
    exit 1
fi

DEV_MAC="$(ssh "${SSH_OPTS[@]}" root@192.168.1.1 "cat /sys/class/net/br-lan/address 2>/dev/null | tr -d ':\r\n'" || true)"
if [[ -z "$DEV_MAC" ]]; then
    DEV_MAC="$(date +%Y%m%d_%H%M%S)"
fi
BACKUP_DIR="${SCRIPT_DIR}/backup/G7615AV5_${DEV_MAC}"
mkdir -p "$BACKUP_DIR"

echo "[3/5] 正在备份本机原厂分区 mtd0~mtd5 到: $BACKUP_DIR"
if ! ssh "${SSH_OPTS[@]}" root@192.168.1.1 "mkdir -p /tmp/backup && for i in 0 1 2 3 4 5; do dd if=/dev/mtd\$i of=/tmp/backup/mtd\$i.bin bs=131072; done"; then
    echo "[错误] 路由器端备份原厂分区失败，已中止刷机！"
    exit 1
fi

if ! scp "${SCP_OPTS[@]}" "${SSH_OPTS[@]}" "root@192.168.1.1:/tmp/backup/mtd*.bin" "${BACKUP_DIR}/"; then
    echo "[错误] 下载原厂备份文件失败，已中止刷机！"
    exit 1
fi

for i in 0 1 2 3 4 5; do
    f="${BACKUP_DIR}/mtd${i}.bin"
    if [[ ! -f "$f" ]]; then
        echo "[错误] 缺少备份文件 mtd${i}.bin，已中止刷机！"
        exit 1
    fi
    size="$(wc -c < "$f" | tr -d ' ')"
    if [[ "$size" -lt 1048576 ]]; then
        echo "[错误] 备份文件 mtd${i}.bin 小于 1MB（可能损坏），已中止刷机！"
        exit 1
    fi
done
ssh "${SSH_OPTS[@]}" root@192.168.1.1 "rm -rf /tmp/backup" >/dev/null 2>&1 || true
echo "[成功] 6 个原厂只读与校准分区 (mtd0~mtd5) 已完整备份！"

echo "[4/5] 上传正式版固件到路由器 /tmp/ ..."
if ! scp "${SCP_OPTS[@]}" "${SSH_OPTS[@]}" "$FW_FILE" "root@192.168.1.1:/tmp/"; then
    echo "[错误] 上传正式版固件失败！"
    exit 1
fi

echo "[5/5] 格式化 mtd7(ubi) 并刷入正式固件（完成后路由器将自动重启）..."
# shellcheck disable=SC2029
ssh "${SSH_OPTS[@]}" root@192.168.1.1 "ubidetach -m 7 2>/dev/null || true; ubiformat /dev/mtd7 -y && sysupgrade -n '/tmp/${FW_FILE}'" || true

COPIED=0
if command -v pbcopy >/dev/null 2>&1; then
    printf '%s' "$UBOOT_CMD" | pbcopy && COPIED=1
elif command -v wl-copy >/dev/null 2>&1; then
    printf '%s' "$UBOOT_CMD" | wl-copy && COPIED=1
elif command -v xclip >/dev/null 2>&1; then
    printf '%s' "$UBOOT_CMD" | xclip -selection clipboard && COPIED=1
elif command -v xsel >/dev/null 2>&1; then
    printf '%s' "$UBOOT_CMD" | xsel --clipboard --input && COPIED=1
fi

echo
echo "============================================================"
echo "  固件刷写已触发！请立刻切回串口窗口 (screen / minicom)！"
echo "============================================================"
echo "  1. 看到 U-Boot 启动瞬间狂按回车，停在 => 提示符。"
if [[ "$COPIED" -eq 1 ]]; then
    echo "  2. 已自动复制下面这行到剪贴板，直接粘贴并回车："
else
    echo "  2. 请复制下面这行，粘贴到串口并回车："
fi
echo "     $UBOOT_CMD"
echo "  3. 接着逐行输入下面 3 条命令完成固化："
echo "     printenv bootcmd"
echo "     saveenv"
echo "     reset"
echo
echo "  重启约 30 秒后："
echo "  - 将电脑有线网卡改回自动获取 IP (DHCP)，可重新打开 Wi-Fi 与防火墙"
echo "  - 上级网线插 2.5G 口 (lan1)，PC 插千兆口 (LAN2~LAN4)"
echo "  - 浏览器打开 http://192.168.10.1 （root / 初始无密码，主机名 Trouvai11e）"
echo "  - 默认 Wi-Fi：ZWRT-2.4G / ZWRT-5G，初始密码 12345678（请第一时间修改！）"
echo "  - 本机原厂备份位于: $BACKUP_DIR"
echo "  - macOS 若之前启动了 tftpd，刷完可关闭："
echo "    sudo launchctl unload -w /System/Library/LaunchDaemons/tftp.plist"
echo "============================================================"
