@echo off
setlocal EnableDelayedExpansion
chcp 65001 >nul
cd /d "%~dp0"

set "FW_FILE="
if exist "zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin" (
    set "FW_FILE=zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin"
) else if exist "immortalwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin" (
    set "FW_FILE=immortalwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin"
) else (
    for %%B in (*zte_g7615av5-squashfs-sysupgrade-r*.bin) do (
        if "!FW_FILE!"=="" set "FW_FILE=%%~nxB"
    )
)
set "UBOOT_CMD=setenv bootcmd 'mtd read spi-nand0 0x88000000 0x1700000 0x1000000; bootm 0x88000000#config-1'"

echo ============================================================
echo   ZTE ZXHN G7615AV5 一键备份与刷机脚本 (Windows)
echo ============================================================
echo.

if "%FW_FILE%"=="" (
    echo [错误] 当前目录下找不到正式固件:
    echo        zwrt-zte-zx279133-zte_g7615av5-squashfs-sysupgrade.bin
    echo 请把本脚本和 .bin 固件放在同一个纯英文目录后再双击运行。
    pause
    exit /b 1
)

echo [信息] 检测到正式固件: %FW_FILE%

set "SCP_OPT=-O"
scp -O 2>&1 | findstr /i /c:"unknown option" /c:"illegal option" >nul && set "SCP_OPT="

echo [1/5] 清理旧的 192.168.1.1 SSH 主机指纹...
ssh-keygen -R 192.168.1.1 >nul 2>&1

echo [2/5] 检测内存版连接状态并核对 mtd7=ubi 分区...
ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new root@192.168.1.1 "grep -q '^mtd7:.*\"ubi\"' /proc/mtd"
if errorlevel 1 (
    echo [错误] 无法通过 SSH 连上 192.168.1.1，或设备不是 G7615AV5（mtd7 不是 ubi）。
    echo 请确认：1. 已用 initramfs.itb 启动到内存版；2. 网线接在 LAN2~LAN4；3. 电脑 IP 为 192.168.1.100。
    pause
    exit /b 1
)

set "DEV_MAC="
for /f "usebackq delims=" %%M in (`ssh -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new root@192.168.1.1 "cat /sys/class/net/br-lan/address 2>/dev/null | tr -d ':\r\n'"`) do set "DEV_MAC=%%M"
if "%DEV_MAC%"=="" (
    for /f "usebackq delims=" %%T in (`powershell -NoProfile -Command "Get-Date -Format 'yyyyMMdd_HHmmss'"`) do set "DEV_MAC=%%T"
)
set "BACKUP_DIR=%~dp0backup\G7615AV5_%DEV_MAC%"
if not exist "%BACKUP_DIR%" mkdir "%BACKUP_DIR%"

echo [3/5] 正在备份本机原厂分区 mtd0~mtd5 到: %BACKUP_DIR%
ssh -o StrictHostKeyChecking=accept-new root@192.168.1.1 "mkdir -p /tmp/backup && for i in 0 1 2 3 4 5; do dd if=/dev/mtd$i of=/tmp/backup/mtd$i.bin bs=131072; done"
if errorlevel 1 (
    echo [错误] 路由器端备份原厂分区失败，已中止刷机！
    pause
    exit /b 1
)

scp %SCP_OPT% -o StrictHostKeyChecking=accept-new root@192.168.1.1:/tmp/backup/mtd*.bin "%BACKUP_DIR%"
if errorlevel 1 (
    echo [错误] 下载原厂备份文件失败，已中止刷机！
    pause
    exit /b 1
)

for %%i in (0 1 2 3 4 5) do (
    if not exist "%BACKUP_DIR%\mtd%%i.bin" (
        echo [错误] 缺少备份文件 mtd%%i.bin，已中止刷机！
        pause
        exit /b 1
    )
    for %%F in ("%BACKUP_DIR%\mtd%%i.bin") do (
        if %%~zF LSS 1048576 (
            echo [错误] 备份文件 mtd%%i.bin 小于 1MB（可能损坏），已中止刷机！
            pause
            exit /b 1
        )
    )
)
ssh -o StrictHostKeyChecking=accept-new root@192.168.1.1 "rm -rf /tmp/backup" >nul 2>&1
echo [成功] 6 个原厂只读与校准分区 (mtd0~mtd5) 已完整备份！

echo [4/5] 上传正式版固件到路由器 /tmp/ ...
scp %SCP_OPT% -o StrictHostKeyChecking=accept-new "%FW_FILE%" root@192.168.1.1:/tmp/
if errorlevel 1 (
    echo [错误] 上传正式版固件失败！
    pause
    exit /b 1
)

echo [5/5] 格式化 mtd7(ubi) 并刷入正式固件（完成后路由器将自动重启）...
ssh -o StrictHostKeyChecking=accept-new root@192.168.1.1 "ubidetach -m 7 2>/dev/null || true; ubiformat /dev/mtd7 -y && sysupgrade -n '/tmp/%FW_FILE%'"

<nul set /p "=%UBOOT_CMD%" | clip
echo.
echo ============================================================
echo   固件刷写已触发！请立刻切回 MobaXterm 串口 (COM) 窗口！
echo ============================================================
echo   1. 看到 U-Boot 启动瞬间狂按回车，停在 =^> 提示符。
echo   2. 已自动复制下面这行到你的剪贴板，直接在串口右键粘贴并回车：
echo      %UBOOT_CMD%
echo   3. 接着逐行输入下面 3 条命令完成固化：
echo      printenv bootcmd
echo      saveenv
echo      reset
echo.
echo   重启约 30 秒后：
echo   - 将电脑有线网卡改回自动获取 IP (DHCP)，重新开启防火墙和 Wi-Fi
echo   - 上级网线插 2.5G 口 (lan1)，PC 插千兆口 (LAN2~LAN4)
echo   - 浏览器打开 http://192.168.10.1 （root / 初始无密码，主机名 Trouvai11e）
echo   - 默认 Wi-Fi：ZWRT-2.4G / ZWRT-5G，初始密码 12345678（请第一时间修改！）
echo   - 本机原厂备份位于: %BACKUP_DIR%
echo ============================================================
pause
exit /b 0
