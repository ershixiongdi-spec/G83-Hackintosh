#!/bin/bash
# ============================================================
#  macOS装机助手 v1.4.0
#  dynabook G83 / i5-1145G7 黑苹果 · macOS 侧检查与收尾工具
#
#  用法（FAT32 的 U 盘拷不进执行权限，必须先拷到桌面）：
#    1. 把这个文件从 U 盘拷到桌面
#    2. 打开「终端」，输入下面两行（把路径改成实际文件名）
#         cd ~/Desktop
#         chmod +x macOS装机助手.sh
#    3. 运行：  ./macOS装机助手.sh
#    或直接：  bash ~/Desktop/macOS装机助手.sh
# ============================================================

VERSION="1.4.0"
LINE="────────────────────────────────────────────────────────"

c_reset="\033[0m"; c_red="\033[31m"; c_grn="\033[32m"
c_yel="\033[33m"; c_cyan="\033[36m"; c_bold="\033[1m"

say()  { printf "%b\n" "$1"; }
ok()   { printf "  %b✔%b %s\n" "$c_grn" "$c_reset" "$1"; }
bad()  { printf "  %b✘%b %s\n" "$c_red" "$c_reset" "$1"; }
warn() { printf "  %b⚠%b %s\n" "$c_yel" "$c_reset" "$1"; }
info() { printf "  · %s\n" "$1"; }
head1() { printf "\n%b%s%b\n" "$c_bold$c_cyan" "$1" "$c_reset"; printf "%s\n" "$LINE"; }

pause_it() { printf "\n按回车返回主菜单..."; read -r _; }

need_sudo() {
    if sudo -n true 2>/dev/null; then return 0; fi
    say "${c_yel}这一步需要管理员权限，请输入你的开机密码（输入时不显示字符）${c_reset}"
    sudo -v || { bad "没有拿到管理员权限，已取消"; return 1; }
}

# 取某个分区的挂载点；未挂载时输出空字符串
esp_mountpoint() {
    local mp
    mp=$(diskutil info "$1" 2>/dev/null | sed -n 's/^[[:space:]]*Mount Point:[[:space:]]*//p' | head -1)
    case "$mp" in
        ""|"Not mounted") printf '' ;;
        *) printf '%s' "$mp" ;;
    esac
}

# 依次尝试所有 EFI 分区，输出第一个「真正含 OpenCore」的挂载点
# 不再写死 /Volumes/EFI —— 挂载点可能叫 EFI 1，也可能是别的名字
mount_esp() {
    local id mp
    for id in $(diskutil list 2>/dev/null | awk '/EFI/ && $NF ~ /^disk[0-9]+s[0-9]+$/ {print $NF}' | sort -u); do
        mp=$(esp_mountpoint "$id")
        if [ -z "$mp" ]; then
            sudo diskutil mount "$id" >/dev/null 2>&1
            mp=$(esp_mountpoint "$id")
        fi
        # 挂不上多半是 Windows 留下的脏 FAT 标志，先修复再挂一次
        if [ -z "$mp" ]; then
            sudo fsck_msdos -y "/dev/r${id}" >/dev/null 2>&1
            sudo diskutil mount "$id" >/dev/null 2>&1
            mp=$(esp_mountpoint "$id")
        fi
        if [ -n "$mp" ] && [ -f "$mp/EFI/OC/OpenCore.efi" ]; then
            printf '%s' "$mp"
            return 0
        fi
    done
    return 1
}

# 读取当前 boot-args（OpenCore 传进来的启动参数）
bootargs_now() {
    nvram -p 2>/dev/null | grep -m1 '^boot-args' | awk '{$1=""; sub(/^[[:space:]]*/,""); print}'
}

# 读取 csr-active-config 的原始字节，输出形如 03080000
csr_bytes() {
    nvram -p 2>/dev/null | grep -m1 'csr-active-config' | awk '{print $2}' | tr -d '%' | tr 'A-Z' 'a-z'
}

# 取已加载 kext 的版本号
kext_ver() {
    kextstat 2>/dev/null | grep -i "$1" | head -1 | sed -n 's/.*(\([0-9][0-9.]*\)).*/\1/p'
}

# 显卡显存那一行的数值
vram_total() {
    system_profiler SPDisplaysDataType 2>/dev/null | grep -i "VRAM" | head -1 | sed 's/.*: *//'
}

# 在 config.plist 里搜含关键字的字符串（用来查 Kernel → Add 的登记项）
efi_strings() {
    plutil -convert xml1 -o - "$1/EFI/OC/config.plist" 2>/dev/null \
        | grep -o '<string>[^<]*</string>' | sed 's/<[^>]*>//g' | grep -i "$2"
}

# ────────────────────────────── 1. 系统概览
show_overview() {
    head1 "一、系统概览"
    local model cpu mem disk macos build
    model=$(sysctl -n hw.model 2>/dev/null)
    cpu=$(sysctl -n machdep.cpu.brand_string 2>/dev/null)
    mem=$(( $(sysctl -n hw.memsize 2>/dev/null) / 1073741824 ))
    macos=$(sw_vers -productVersion 2>/dev/null)
    build=$(sw_vers -buildVersion 2>/dev/null)

    info "机型标识：$model"
    info "处理器：  $cpu"
    info "内存：    ${mem} GB"
    info "系统版本：macOS $macos ($build)"

    if [ "$model" = "MacBookPro16,2" ] || [ "$(echo "$model" | cut -c1-10)" = "MacBookPro" ]; then
        ok "机型已被正确伪装成 MacBookPro（三码生效）"
    else
        warn "机型标识不像 MacBookPro，可能三码没写对或仍在使用 Generic"
    fi
    if [ "$mem" -lt 8 ] 2>/dev/null; then
        warn "内存只有 ${mem} GB，Sequoia 跑起来会比较吃力"
    fi

    printf "\n%b显卡与加速状态%b\n" "$c_bold" "$c_reset"
    system_profiler SPDisplaysDataType 2>/dev/null | sed -n '1,24p' | sed 's/^/  /'
    printf "\n"
    local vram
    vram=$(system_profiler SPDisplaysDataType 2>/dev/null | grep -i "VRAM" | head -1)
    if echo "$vram" | grep -qi "dynamic\|1536\|2048"; then
        ok "显存有正常数值，核显加速基本可用：$vram"
    else
        warn "显存信息异常（常见是 7 MB），核显还没加速：$vram"
        info "需要两件事同时到位：EFI 里有 WhateverXe.kext，并且装过 WhateverXe-Graphics 安装包"
        info "装完重启再看这里，正常应显示 1536 MB 且 Metal 支持"
    fi

    printf "\n%b系统完整性保护（SIP）%b\n" "$c_bold" "$c_reset"
    local sip
    sip=$(csrutil status 2>/dev/null)
    info "$sip"
    pause_it
}

# ────────────────────────────── 2. 磁盘布局
show_disk() {
    head1 "二、磁盘布局"
    diskutil list | sed 's/^/  /'
    printf "\n"
    say "${c_yel}双系统应该看到：EFI / Microsoft 分区 / Apple APFS 容器 / Recovery${c_reset}"
    local apfs_count
    apfs_count=$(diskutil list | grep -c "Apple_APFS")
    if [ "$apfs_count" -gt 0 ]; then
        ok "检测到 APFS 容器，macOS 已装在这块盘上"
    else
        bad "没找到 APFS 容器，macOS 可能没装成功"
    fi
    printf "\n%b挂载状态%b\n" "$c_bold" "$c_reset"
    df -h | grep -E "Filesystem|/dev/disk" | sed 's/^/  /'
    pause_it
}

# ────────────────────────────── 3. EFI 检查与备份
check_efi() {
    head1 "三、OpenCore EFI 检查与备份"
    need_sudo || { pause_it; return; }

    local espmp
    if ! espmp=$(mount_esp); then
        bad "所有 EFI 分区都没找到含 OpenCore 的目录"
        say ""
        say "  ${c_yel}可以手动确认（逐条执行，把 disk0s1 换成你的 EFI 分区）${c_reset}"
        say "    ${c_cyan}diskutil list | grep -i efi${c_reset}"
        say "    ${c_cyan}sudo diskutil mount disk0s1${c_reset}"
        say "    ${c_cyan}ls -1 /Volumes${c_reset}"
        say "  挂上之后用 Finder 打开那个 EFI 磁盘，把里面的 EFI 文件夹拖到桌面，"
        say "  效果和自动备份完全一样。"
        pause_it; return
    fi
    ok "EFI 已挂载：$espmp"

    printf "\n%bEFI 目录内容%b\n" "$c_bold" "$c_reset"
    ls -1 "$espmp/EFI" | sed 's/^/  /'

    if [ -f "$espmp/EFI/OC/OpenCore.efi" ]; then
        ok "OpenCore.efi 存在"
        local ver
        ver=$(strings "$espmp/EFI/OC/OpenCore.efi" 2>/dev/null | grep -m1 -o "REL-[0-9]*-[0-9]*-[0-9]*")
        [ -n "$ver" ] && info "版本标记：$ver"
    else
        bad "缺少 OpenCore.efi，引导可能损坏"
    fi

    local bootx
    bootx=$(ls "$espmp/EFI/BOOT/" 2>/dev/null | head -3 | tr '\n' ' ')
    info "BOOT 目录：$bootx"

    for k in Lilu WhateverGreen WhateverXe VirtualSMC AppleALC; do
        if [ -d "$espmp/EFI/OC/Kexts/$k.kext" ]; then
            ok "kext 存在：$k"
        else
            warn "kext 缺失：$k"
        fi
    done

    if [ -d "$espmp/EFI/OC/Kexts/WhateverGreen.kext" ] && [ -d "$espmp/EFI/OC/Kexts/WhateverXe.kext" ]; then
        bad "WhateverGreen 与 WhateverXe 同时在 EFI 里 —— 两者互斥，必须只留一个"
    fi

    printf "\n是否把整个 EFI 备份到桌面？(y/N) "
    read -r ans
    if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
        local dst="$HOME/Desktop/EFI备份_$(date +%Y%m%d_%H%M)"
        rm -rf "$dst"
        cp -R "$espmp/EFI" "$dst" 2>/dev/null
        if [ -f "$dst/OC/OpenCore.efi" ]; then
            ok "已备份到：$dst"
            info "含 $(find "$dst" -type f 2>/dev/null | wc -l | tr -d ' ') 个文件"
        else
            bad "备份失败，检查桌面是否可写、磁盘空间是否足够"
        fi
    fi
    pause_it
}

# ────────────────────────────── 4. 时间与时区
fix_time() {
    head1 "四、时间与时区（双系统必做）"
    need_sudo || { pause_it; return; }
    info "当前时区：$(sudo systemsetup -gettimezone 2>/dev/null | sed 's/Time Zone: //')"
    info "当前时间：$(date '+%Y-%m-%d %H:%M:%S')"
    printf "\n"
    say "Windows 把硬件时钟当本地时间，macOS 当 UTC，所以两边会差 8 小时。"
    say "正确做法是在 ${c_bold}Windows${c_reset} 里执行："
    say "  ${c_cyan}reg add \"HKLM\\SYSTEM\\CurrentControlSet\\Control\\TimeZoneInformation\" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f${c_reset}"
    say "然后在 Windows 里重启一次，再回 macOS 看时间是否正确。"
    printf "\n"
    say "本机 macOS 侧还能顺手做两件事："
    printf "  1) 设为自动设置时区\n  2) 立即与苹果时间服务器同步\n"
    printf "\n是否执行？(y/N) "
    read -r ans
    if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
        need_sudo || { pause_it; return; }
        sudo systemsetup -setusingnetworktime on  >/dev/null 2>&1 && ok "网络时间已开启"
        sudo systemsetup -settimezone Asia/Shanghai >/dev/null 2>&1 && ok "时区设为 Asia/Shanghai"
        sudo sntp -sS time.apple.com >/dev/null 2>&1 && ok "已与 time.apple.com 同步"
        info "现在：$(date '+%Y-%m-%d %H:%M:%S')"
    fi
    pause_it
}

# ────────────────────────────── 5. kext 加载情况
show_kext() {
    head1 "五、第三方 kext 加载情况"
    say "这些是黑苹果必需的驱动，缺一个就会出现对应硬件不工作。"
    printf "\n"
    local km
    km=$(kextstat 2>/dev/null | grep -v com.apple)
    if [ -z "$km" ]; then
        bad "没有任何第三方 kext 加载，OpenCore 的 Kernel → Add 可能没配好"
    else
        echo "$km" | awk '{printf "  %-38s %s\n", $6, $7}'
    fi
    printf "\n%b关键驱动逐项确认%b\n" "$c_bold" "$c_reset"
    check_kext_one "as.vit9696.Lilu"        "Lilu（所有补丁的地基）"
    check_kext_one "VirtualSMC"             "VirtualSMC（传感器/电源）"
    check_kext_one "AppleALC"               "AppleALC（声卡）"
    check_kext_one "WhateverGreen"          "WhateverGreen（核显通用补丁）"
    check_kext_one "WhateverXe"             "WhateverXe（Intel Xe 核显适配）"
    check_kext_one "AppleIntelTGLCompat"    "AppleIntelTGLCompat（Xe 图形驱动本体）"
    check_kext_one "AMFIPass\|AMFIAnchor"   "AMFI 放行（签名校验绕过）"
    check_kext_one "itlwm\|AirportItlwm"    "Intel 无线网卡"

    printf "\n%b显卡驱动状态判断%b\n" "$c_bold" "$c_reset"
    local ks
    ks=$(kextstat 2>/dev/null)
    if echo "$ks" | grep -q "WhateverGreen" && echo "$ks" | grep -q "WhateverXe"; then
        bad "WhateverGreen 与 WhateverXe 同时加载 —— 两者互斥，必须只保留一个"
    fi
    if echo "$ks" | grep -q "WhateverXe"; then
        if echo "$ks" | grep -q "AppleIntelTGLCompat"; then
            ok "Xe 图形驱动已绑定，核显加速正常"
        else
            warn "WhateverXe 已在跑，但图形驱动没绑定 —— 还没装 WhateverXe-Graphics 安装包"
            info "配套关系：WhateverXe 0.8.7 ↔ WhateverXe-Graphics 0.4.6"
            info "boot-args：$(bootargs_now)"
            info "直接回主菜单按 9，会先查 injector / boot-args / SIP，再一键装"
            info "装完必须重启，重启后再回来看这一项"
        fi
    elif echo "$ks" | grep -q "WhateverGreen"; then
        warn "当前是 WhateverGreen 在管核显，Xe 架构下它会退化成 7 MB 显存"
        info "要加速必须换成 WhateverXe.kext + WhateverXe-Graphics 安装包"
    fi
    pause_it
}

check_kext_one() {
    if kextstat 2>/dev/null | grep -Eq "$1"; then
        ok "$2"
    else
        warn "$2 —— 未加载"
    fi
}

# ────────────────────────────── 6. 硬件功能自检
check_hw() {
    head1 "六、硬件功能自检"
    printf "%b无线网卡%b\n" "$c_bold" "$c_reset"
    local wifi
    wifi=$(networksetup -listallhardwareports 2>/dev/null | grep -A2 "Wi-Fi" | grep "Device" | awk '{print $2}')
    if [ -n "$wifi" ]; then
        info "接口：$wifi"
        if ifconfig "$wifi" 2>/dev/null | grep -q "status: active"; then
            ok "Wi-Fi 已连接：$(networksetup -getairportnetwork "$wifi" 2>/dev/null | sed 's/.*: //')"
        else
            warn "接口在，但没连热点 —— 打开 Wi-Fi 连一个网络就行，驱动不用动"
        fi
    else
        bad "没找到 Wi-Fi 接口，Intel 网卡驱动（AirportItlwm/itlwm）可能没装上"
    fi

    printf "\n%b蓝牙%b\n" "$c_bold" "$c_reset"
    local btinfo
    btinfo=$(system_profiler SPBluetoothDataType 2>/dev/null)
    if ! printf '%s' "$btinfo" | grep -qi "Controller"; then
        bad "系统里没有蓝牙控制器 —— IntelBluetoothFirmware + BlueToolFixup 没生效"
    elif printf '%s' "$btinfo" | grep -q "Bluetooth Power: On"; then
        ok "蓝牙已开启"
    else
        warn "蓝牙控制器在，但开关是关的 —— 去控制中心打开再看"
    fi

    printf "\n%b音频%b\n" "$c_bold" "$c_reset"
    local adev
    adev=$(system_profiler SPAudioDataType 2>/dev/null | grep -E "^ {8}[^ ].*:$" | sed 's/^ *//; s/:$//')
    if [ -n "$adev" ]; then
        info "设备清单：$(printf '%s' "$adev" | tr '\n' '、')"
    fi
    if system_profiler SPAudioDataType 2>/dev/null | grep -q "Default Output Device: Yes"; then
        ok "有默认输出设备"
    else
        bad "没有任何输出设备（只有麦克风）—— 声卡 layout-id 对不上"
        info "回主菜单按 10，可以逐个试 layout，不用手敲命令"
    fi

    printf "\n%b电池%b\n" "$c_bold" "$c_reset"
    if pmset -g batt 2>/dev/null | grep -q "InternalBattery"; then
        ok "$(pmset -g batt | grep InternalBattery | sed 's/.*InternalBattery[^0-9]*//')"
    else
        warn "读不到内置电池，检查 EC 相关补丁"
    fi

    printf "\n%b亮度与睡眠%b\n" "$c_bold" "$c_reset"
    info "当前亮度：$(brightness 2>/dev/null || echo '需安装 brightness 工具，也可以直接按 F1/F2')"
    local hm
    hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
    info "hibernatemode：${hm:-读不到}"
    if [ "$hm" = "3" ]; then
        warn "3 是笔记本默认的「休眠到磁盘」，黑苹果容易唤醒黑屏 —— 建议按 10 改成 0"
    fi
    pause_it
}

# ────────────────────────────── 7. 常用系统调整
tweaks() {
    head1 "七、常用系统调整"
    say "下面每项都会单独确认，不会一次全做。"
    printf "\n"

    printf "1) 允许安装任意来源的 App（关闭 Gatekeeper 限制）(y/N) "
    read -r a1
    if [ "$a1" = "y" ]; then
        need_sudo && sudo spctl --master-disable && ok "已允许任何来源"
    fi

    printf "2) 让 Finder 显示隐藏文件与扩展名 (y/N) "
    read -r a2
    if [ "$a2" = "y" ]; then
        defaults write com.apple.finder AppleShowAllFiles -bool true
        defaults write NSGlobalDomain AppleShowAllExtensions -bool true
        killall Finder 2>/dev/null
        ok "已开启，Finder 已重启"
    fi

    printf "3) 关闭「磁盘未正常推出」的提示音干扰 (y/N) "
    read -r a3
    if [ "$a3" = "y" ]; then
        need_sudo && sudo nvram BootAudio=%00 && ok "已关闭开机音"
    fi

    printf "4) 显示电池百分比 (y/N) "
    read -r a4
    if [ "$a4" = "y" ]; then
        defaults write com.apple.controlcenter BatteryShowPercentage -bool true
        killall ControlCenter 2>/dev/null
        ok "已开启"
    fi
    pause_it
}

# ────────────────────────────── 8. 诊断报告
make_report() {
    head1 "八、生成诊断报告"
    local f="$HOME/Desktop/macOS诊断报告_$(date +%Y%m%d_%H%M).txt"
    {
        echo "================ 系统概览 ================"
        echo "生成时间：$(date '+%Y-%m-%d %H:%M:%S')"
        echo "机型：$(sysctl -n hw.model)"
        echo "CPU：$(sysctl -n machdep.cpu.brand_string)"
        echo "内存：$(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
        echo "系统：$(sw_vers -productName) $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
        echo "SIP：$(csrutil status)"
        echo
        echo "================ 磁盘布局 ================"
        diskutil list
        echo
        echo "================ 第三方 kext ================"
        kextstat | grep -v com.apple
        echo
        echo "================ 显卡 ================"
        system_profiler SPDisplaysDataType
        echo
        echo "================ 音频 ================"
        system_profiler SPAudioDataType
        echo
        echo "================ 蓝牙 ================"
        system_profiler SPBluetoothDataType
        echo
        echo "================ 电源 ================"
        pmset -g
        echo
        echo "================ EFI 目录 ================"
        local esp_dbg
        esp_dbg=$(mount_esp 2>/dev/null)
        if [ -n "$esp_dbg" ]; then
            echo "挂载点：$esp_dbg"
            find "$esp_dbg/EFI" -maxdepth 2 | head -40
            echo
            echo "---- EFI/OC/Kexts ----"
            ls -1 "$esp_dbg/EFI/OC/Kexts" 2>/dev/null
            echo
            echo "---- config.plist 里的 Kernel → Add ----"
            plutil -convert xml1 -o - "$esp_dbg/EFI/OC/config.plist" 2>/dev/null \
                | grep -o '<string>[^<]*\.kext</string>' | sed 's/<[^>]*>//g' | sort -u
        else
            echo "EFI 未挂载（可先执行第 3 项）"
        fi
        echo
        echo "================ 显卡驱动前提 ================"
        echo "boot-args：$(bootargs_now)"
        echo "csr-active-config：$(csr_bytes)"
        echo "WhateverXe：$(kext_ver WhateverXe)  AppleIntelTGLCompat：$(kext_ver AppleIntelTGLCompat)"
        echo "VRAM：$(vram_total)"
        echo
        echo "================ 声卡与电源 ================"
        echo "alcid：$(cur_alcid)"
        echo "hibernatemode：$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')"
        echo "--- HDA codec ---"
        ioreg -l 2>/dev/null | grep -i "IOHDACodec" | head -6
        echo
        echo "--- 音频设备（8 空格开头的是设备名）---"
        system_profiler SPAudioDataType 2>/dev/null | grep -E "^ {4,8}[^ ].*" | head -20
    } > "$f" 2>&1
    ok "报告已保存：$f"
    info "大小：$(du -h "$f" | awk '{print $1}')"
    printf "\n把这个文件拖进对话，就能据此判断缺什么驱动。\n"
    pause_it
}

# ────────────────────────────── 9. Intel Xe 显卡驱动
XE_VER="0.4.6"
XE_PKG_URL="https://github.com/b00t0x/WhateverXe-Graphics/releases/download/v${XE_VER}/WhateverXe-Graphics-${XE_VER}.pkg"
XE_ANCHOR_TGZ="https://codeload.github.com/b00t0x/AMFIAnchor/tar.gz/refs/heads/main"

xe_graphics() {
    head1 "九、Intel Xe 显卡驱动（WhateverXe Graphics）"
    say "目的：让 0x9A49 核显真正绑定驱动，显存从 7 MB 变成 1536 MB，Metal 可用。"
    say "这个安装包装在 /Library，不碰 EFI、不改系统快照，装错可以用 uninstall.sh 卸掉。"

    printf "\n%b当前状态%b\n" "$c_bold" "$c_reset"
    local vram wx lilu tgl
    vram=$(vram_total); wx=$(kext_ver WhateverXe); lilu=$(kext_ver Lilu); tgl=$(kext_ver AppleIntelTGLCompat)
    info "系统版本：macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
    info "显存：${vram:-读不到}"
    info "Lilu：${lilu:-未加载}　WhateverXe：${wx:-未加载}　AppleIntelTGLCompat：${tgl:-未加载}"

    case "$(sw_vers -productVersion)" in
        15.8*) ok "系统版本在官方支持范围内（Sequoia 15.8.x）" ;;
        *)     warn "官方只保证 Sequoia 15.8.x，当前是 $(sw_vers -productVersion)，可能装不上" ;;
    esac

    if [ -n "$tgl" ]; then
        ok "图形驱动已经装过（AppleIntelTGLCompat $tgl 已加载），不必重复安装"
        info "如果显存仍是 7 MB，问题在 boot-args 或 SIP，不在安装包"
        pause_it; return
    fi
    if [ -z "$wx" ]; then
        bad "WhateverXe 没加载，先解决这个再装图形驱动"
        pause_it; return
    fi

    need_sudo || { pause_it; return; }

    local espmp
    if ! espmp=$(mount_esp); then
        bad "EFI 挂不上。先回主菜单跑第 3 项，EFI 挂上并备份好再回来"
        pause_it; return
    fi
    info "EFI：$espmp"

    local kexts problems inj_kext inj_cfg ba ba_ok csr
    kexts="$espmp/EFI/OC/Kexts"
    problems=0

    printf "\n%b装包前的前提检查（缺一项都别装，装了只会白重启）%b\n" "$c_bold" "$c_reset"

    # ① WhateverGreen 互斥
    if [ -d "$kexts/WhateverGreen.kext" ]; then
        bad "EFI 里有 WhateverGreen.kext —— 与 WhateverXe 互斥，必须先删掉";
        problems=$((problems+1))
    else
        ok "没有 WhateverGreen 干扰"
    fi

    # ② AMFIAnchor 本体
    if [ -d "$kexts/AMFIAnchor.kext" ]; then
        ok "AMFIAnchor.kext 在 EFI/OC/Kexts"
    else
        bad "EFI/OC/Kexts 里没有 AMFIAnchor.kext"
        problems=$((problems+1))
    fi

    # ③ 信任锚点 injector（没有它，驱动的自签 CA 不被系统信任）
    inj_kext=""
    for k in AMFIAnchorInjector WhateverXeAnchor AMFIAnchorInjectorXe; do
        if [ -d "$kexts/$k.kext" ]; then inj_kext="$k.kext"; break; fi
    done
    if [ -n "$inj_kext" ]; then
        ok "信任锚点 kext：$inj_kext"
    else
        bad "缺 AMFIAnchorInjector.kext —— 装完驱动系统不认它的签名，驱动照样不加载"
        problems=$((problems+1))
    fi

    # ④ config.plist 的 Kernel → Add 必须登记过锚点
    inj_cfg=$(efi_strings "$espmp" "Injector" | grep -i '\.kext' | tr '\n' ' ')
    if [ -z "$inj_cfg" ]; then
        inj_cfg=$(efi_strings "$espmp" "Anchor" | grep -i '\.kext' | grep -v '^AMFIAnchor\.kext$' | tr '\n' ' ')
    fi
    if [ -n "$inj_cfg" ]; then
        ok "Kernel → Add 已登记：$(printf '%s' "$inj_cfg" | cut -c1-60)"
    else
        bad "config.plist 的 Kernel → Add 里没有锚点条目（不登记就不会加载）"
        problems=$((problems+1))
    fi

    # ⑤ boot-args
    ba=$(bootargs_now)
    ba_ok=1
    if [ -z "$ba" ]; then
        bad "boot-args 是空的，需要 -allow3d -disablegfxfirmware"
        ba_ok=0; problems=$((problems+1))
    else
        info "boot-args：$ba"
        printf '%s' "$ba" | grep -q -- "-allow3d"            || { bad "boot-args 缺 -allow3d"; ba_ok=0; problems=$((problems+1)); }
        printf '%s' "$ba" | grep -q -- "-disablegfxfirmware" || { bad "boot-args 缺 -disablegfxfirmware"; ba_ok=0; problems=$((problems+1)); }
        if [ -n "$(printf '%s' "$ba" | grep -oe 'wex[a-z]*=[0-9]*')" ]; then
            info "带 WhateverXe 版本开关：$(printf '%s' "$ba" | grep -oe 'wex[a-z]*=[0-9]*')"
        fi
    fi

    # ⑥ SIP
    csr=$(csr_bytes)
    if [ "$csr" = "03080000" ]; then
        ok "SIP = 03080000（0x803），符合要求"
    else
        bad "csr-active-config 是 ${csr:-未设置}，必须改成 03080000（0x803）"
        problems=$((problems+1))
    fi

    printf "\n"
    if [ "$problems" -gt 0 ]; then
        bad "有 $problems 项不满足，先补再装"
        printf "\n%b逐项怎么补%b\n" "$c_bold" "$c_reset"
        if [ -z "$inj_kext" ] || [ -z "$inj_cfg" ]; then
            say "  1) 锚点 kext：从 github.com/b00t0x/AMFIAnchor 的 Injectors 目录取"
            say "     AMFIAnchorInjector.kext，放进 EFI/OC/Kexts，然后在 config.plist 的"
            say "     Kernel → Add 加一条：BundlePath=AMFIAnchorInjector.kext，"
            say "     PlistPath=Contents/Info.plist，ExecutablePath 留空，"
            say "     MinKernel=20.0.0，MaxKernel=25.99.99，顺序放在 AMFIAnchor 之后。"
        fi
        if [ "$ba_ok" != "1" ]; then
            say "  2) boot-args：在 config.plist 的 NVRAM → Add → 7C436110-AB2A-4BBB-A880-FE41995C9F82"
            say "     的 boot-args 里补上 -allow3d -disablegfxfirmware"
        fi
        if [ "$csr" != "03080000" ]; then
            say "  3) SIP：同一处的 csr-active-config 改成 03080000，或 boot-args 加 -csr-disable"
        fi
        printf "\n是否让脚本自动补齐「锚点 kext + Kernel → Add 登记」这一项？(y/N) "
        read -r ans
        case "$ans" in y|Y) xe_fix_injector "$espmp" ;; esac
        pause_it; return
    fi

    ok "六项前提全部满足，可以装驱动了"
    printf "\n包：WhateverXe-Graphics %s（配套 WhateverXe %s）\n" "$XE_VER" "$wx"
    info "$XE_PKG_URL"
    printf "\n安装会输一次密码，装完必须重启。现在开始？(y/N) "
    read -r ans
    case "$ans" in y|Y) ;; *) info "已取消，系统没做任何改动"; pause_it; return ;; esac

    local pkg="/tmp/WhateverXe-Graphics-${XE_VER}.pkg"
    info "下载中，慢的话等一两分钟..."
    if ! curl -L --fail --progress-bar -o "$pkg" "$XE_PKG_URL"; then
        bad "下载失败，检查网络；也可以浏览器直接打开上面的地址下"
        pause_it; return
    fi
    ok "已下载：$(du -h "$pkg" | awk '{print $1}')"

    info "开始安装（要输管理员密码）..."
    if sudo installer -pkg "$pkg" -target /; then
        ok "安装成功"
        printf "\n%b现在必须重启，不重启驱动不生效%b\n" "$c_bold" "$c_reset"
        info "重启后回主菜单按 1：显存应显示 1536 MB，Metal 支持那一栏应不再是空"
        info "如果还是 7 MB，按 8 生成诊断报告发我"
        printf "\n马上重启？(y/N) "
        read -r r
        case "$r" in y|Y) sudo shutdown -r now ;; *) info "记得自己重启一次" ;; esac
    else
        bad "安装失败"
        info "日志最后 30 行："
        sudo tail -n 30 /var/log/install.log 2>/dev/null | sed 's/^/    /'
        info "常见原因：SIP 不是 0x803、AuxKC 重建失败、磁盘空间不足"
    fi
    pause_it
}

# 自动把 AMFIAnchorInjector.kext 放进 EFI 并在 Kernel → Add 登记
xe_fix_injector() {
    local espmp="$1" kexts tmpd src cfg bak pb cnt
    kexts="$espmp/EFI/OC/Kexts"
    cfg="$espmp/EFI/OC/config.plist"
    [ -d "$kexts" ] || { bad "找不到 $kexts"; return; }
    [ -f "$cfg" ]  || { bad "找不到 config.plist"; return; }

    if [ ! -d "$kexts/AMFIAnchorInjector.kext" ]; then
        tmpd=$(mktemp -d)
        info "下载 AMFIAnchor 仓库（约 1 MB）..."
        if ! curl -L --fail -o "$tmpd/a.tgz" "$XE_ANCHOR_TGZ"; then
            bad "下载失败。手动办法：github.com/b00t0x/AMFIAnchor → Injectors 里把 AMFIAnchorInjector.kext 拖进 EFI/OC/Kexts"
            rm -rf "$tmpd"; return
        fi
        tar -xzf "$tmpd/a.tgz" -C "$tmpd" 2>/dev/null
        src=$(find "$tmpd" -maxdepth 4 -type d -name "AMFIAnchorInjector.kext" 2>/dev/null | head -1)
        if [ -z "$src" ]; then
            bad "压缩包里没找到 AMFIAnchorInjector.kext"; rm -rf "$tmpd"; return
        fi
        cp -R "$src" "$kexts/" && ok "已放入：EFI/OC/Kexts/AMFIAnchorInjector.kext"
        rm -rf "$tmpd"
    else
        ok "AMFIAnchorInjector.kext 已在 EFI/OC/Kexts"
    fi

    bak="$espmp/EFI/OC/config.plist.bak_$(date +%Y%m%d_%H%M)"
    cp "$cfg" "$bak" 2>/dev/null || { bad "config.plist 备份失败，为了安全不动它了"; return; }
    cp "$cfg" "$HOME/Desktop/config.plist.$(date +%Y%m%d_%H%M).bak" 2>/dev/null
    info "config.plist 已备份：$bak（桌面另存一份）"

    pb="/usr/libexec/PlistBuddy"
    cnt=$("$pb" -c "Print :Kernel:Add" "$cfg" 2>/dev/null | grep -c "Dict {")
    [ -z "$cnt" ] && cnt=0

    "$pb" -c "Add :Kernel:Add: dict" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:Arch string x86_64" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:BundlePath string AMFIAnchorInjector.kext" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:Comment string AMFIAnchor Injector" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:Enabled bool true" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:ExecutablePath string " "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:MaxKernel string 25.99.99" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:MinKernel string 20.0.0" "$cfg" >/dev/null 2>&1
    "$pb" -c "Add :Kernel:Add:$cnt:PlistPath string Contents/Info.plist" "$cfg" >/dev/null 2>&1

    if plutil -lint "$cfg" >/dev/null 2>&1 && plutil -convert xml1 -o - "$cfg" 2>/dev/null | grep -q "AMFIAnchorInjector"; then
        ok "Kernel → Add 已加上 AMFIAnchorInjector.kext（排在第 $cnt 位，在 AMFIAnchor 之后）"
        info "重启一次让 injector 生效，再回来按 9 装显卡驱动"
    else
        cp "$bak" "$cfg" 2>/dev/null
        bad "自动改 config.plist 没成功，已还原成原样，系统不受影响"
        info "手动办法：用 ProperTree 打开 config.plist，在 Kernel → Add 里照着 AMFIAnchor 那条"
        info "复制一条，BundlePath 改成 AMFIAnchorInjector.kext，ExecutablePath 清空"
    fi
}

# ────────────────────────────── 10. 声卡与电源
ALC_LIST="3 11 13 21 28 30 66 69 77 99"

# 当前 boot-args 里的 alcid
cur_alcid() {
    bootargs_now | grep -o 'alcid=[0-9]*' | head -1 | cut -d= -f2
}

# 把 ioreg 里的 codec 编号统一转成十六进制（有的是十进制，有的带 0x）
codec_hex() {
    ioreg -l 2>/dev/null | grep -o 'IOHDACodecVendorID" = [0-9a-fA-Fx]*' \
        | sed 's/.*= //' | sort -u | while read -r v; do
            case "$v" in
                0x*|0X*) printf '%s\n' "$(printf '%s' "$v" | sed 's/^0[xX]//')" ;;
                "") ;;
                *)        printf '%x\n' "$v" 2>/dev/null ;;
            esac
        done
}

# 从十六进制串猜 codec 型号（Realtek 的 vendor 是 10ec）
codec_name() {
    case "$1" in
        *10ec0256*) echo "ALC256" ;;
        *10ec0257*) echo "ALC257" ;;
        *10ec0236*) echo "ALC236" ;;
        *10ec0295*) echo "ALC295" ;;
        *10ec0898*|*10ec0899*) echo "ALC898/899" ;;
        *10ec0287*) echo "ALC287" ;;
        *0256*) echo "ALC256" ;;
        *0257*) echo "ALC257" ;;
        *) echo "未知" ;;
    esac
}

# 是否有可用的输出设备
has_output() {
    system_profiler SPAudioDataType 2>/dev/null | grep -q "Default Output Device: Yes"
}

play_test() {
    local f
    for f in /System/Library/Sounds/Glass.aiff /System/Library/Sounds/Ping.aiff; do
        [ -f "$f" ] && afplay "$f" 2>/dev/null && return 0
    done
    return 1
}

# 改 config.plist 里的 alcid（备份 + 校验 + 失败还原）
set_alcid() {
    local id="$1" espmp cfg bak pb key cur new
    if ! espmp=$(mount_esp); then bad "EFI 挂不上，先跑第 3 项"; return 1; fi
    cfg="$espmp/EFI/OC/config.plist"
    [ -f "$cfg" ] || { bad "找不到 config.plist"; return 1; }
    pb=/usr/libexec/PlistBuddy
    key="7C436110-AB2A-4BBB-A880-FE41995C9F82"

    cur=$("$pb" -c "Print :NVRAM:Add:$key:boot-args" "$cfg" 2>/dev/null)
    if [ -z "$cur" ]; then
        bad "config.plist 里没读到 boot-args（NVRAM → Add → $key）"
        return 1
    fi

    case "$cur" in
        *alcid=*) new=$(printf '%s' "$cur" | sed -E "s/alcid=[0-9]+/alcid=${id}/") ;;
        *)        new="$cur alcid=${id}" ;;
    esac
    if [ "$new" = "$cur" ]; then ok "已经是 alcid=${id}，无需修改"; return 0; fi

    bak="$espmp/EFI/OC/config.plist.bak_$(date +%Y%m%d_%H%M)"
    cp "$cfg" "$bak" 2>/dev/null || { bad "备份失败，不动它"; return 1; }
    "$pb" -c "Set :NVRAM:Add:$key:boot-args $new" "$cfg" >/dev/null 2>&1

    if plutil -lint "$cfg" >/dev/null 2>&1 && plutil -convert xml1 -o - "$cfg" 2>/dev/null | grep -q "alcid=${id}"; then
        ok "boot-args 已改成 alcid=${id}"
        info "重启后生效：重启完按 6 看有没有「内置扬声器」"
        return 0
    fi
    cp "$bak" "$cfg" 2>/dev/null
    bad "写入失败，已还原成原样"
    return 1
}

sound_power() {
    head1 "十、声卡与电源"
    need_sudo || { pause_it; return; }

    printf "%b声卡硬件%b\n" "$c_bold" "$c_reset"
    local raw name cur hm
    raw=$(codec_hex | tr '\n' ' ')
    if [ -n "$raw" ]; then
        info "codec 编号（十六进制）：$raw"
        name=$(codec_name "$raw")
        if [ "$name" = "未知" ]; then
            warn "没认出 codec 型号，看上面那几行里的 vendor-id"
        else
            ok "识别为 Realtek $name"
        fi
    else
        warn "读不到 HDA codec（可能声卡没被 AppleHDAController 接管）"
        ioreg -l 2>/dev/null | grep -i "IOHDACodec" | head -3 | cut -c1-100 | sed 's/^/  /' 
    fi

    cur=$(cur_alcid)
    info "当前 alcid：${cur:-未设置（用 AppleALC 默认 layout）}"
    if has_output; then
        ok "有默认输出设备，声卡基本正常"
    else
        bad "没有输出设备 —— layout-id 与这台机器的 codec 对不上"
    fi

    printf "\n%b睡眠%b\n" "$c_bold" "$c_reset"
    hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
    info "hibernatemode：${hm:-读不到}"
    [ "$hm" = "3" ] && warn "3 会让黑苹果唤醒黑屏，建议改 0"

    while true; do
        printf "\n%b下一步%b\n" "$c_bold" "$c_reset"
        say "  1) 播放一声测试音，确认到底有没有声音"
        say "  2) 换一个 layout-id（改完要重启）"
        say "  3) 自动试下一个 layout（先看 ${cur:-默认} 有没有声音）"
        say "  4) 修睡眠：hibernatemode 改 0"
        say "  0) 返回主菜单"
        printf "\n请选择 [0-4]："
        read -r c
        case "$c" in
            1)
                if play_test; then
                    if has_output; then ok "测试音已播放，听到了就是正常"
                    else warn "命令执行了，但没有输出设备 —— 换 layout 才会响"; fi
                else
                    bad "播放失败，没有可用输出设备"
                fi
                ;;
            2)
                printf "可选 layout：%s\n" "$ALC_LIST"
                printf "输入要用的 layout-id（回车取消）："
                read -r lid
                if [ -z "$lid" ]; then info "已取消"; continue; fi
                case "$lid" in
                    *[!0-9]*) warn "只能输数字，比如 11"; continue ;;
                esac
                set_alcid "$lid"
                ;;
            3)
                local next="" i hit=0
                for i in $ALC_LIST; do
                    if [ "$hit" = "1" ]; then next="$i"; break; fi
                    [ "$i" = "$cur" ] && hit=1
                done
                [ -z "$cur" ] && next=$(echo "$ALC_LIST" | awk '{print $1}')
                [ -z "$next" ] && next=$(echo "$ALC_LIST" | awk '{print $1}')
                info "下一个候选：$next"
                set_alcid "$next"
                printf "\n现在重启去试？(y/N) "
                read -r rr
                case "$rr" in y|Y) sudo shutdown -r now ;; *) info "手动重启后按 6 检查输出设备" ;; esac
                ;;
            4)
                sudo pmset -a hibernatemode 0 standby 0 autopoweroff 0 >/dev/null 2>&1
                hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
                if [ "$hm" = "0" ]; then ok "已改成 hibernatemode 0（睡眠改为纯内存挂起）"
                else bad "改不动，检查 SIP 或磁盘权限"; fi
                ;;
            0) return ;;
            *) printf "%b无效选项%b\n" "$c_red" "$c_reset" ;;
        esac
    done
}

# ────────────────────────────── 11. 我该按哪个
now_tz() {
    readlink /etc/localtime 2>/dev/null | sed 's|.*zoneinfo/||'
}

checklist() {
    head1 "十一、我该按哪个？（按当前状态给下一步）"
    say "脚本按装机顺序分五步，下面逐项体检；第一条打 ✘ 的就是你现在该按的。"
    local vram tgl hm tz wifi next cur
    next=""

    printf "\n%b第一步 · 了解现状%b\n" "$c_bold" "$c_reset"
    ok "已进桌面：macOS $(sw_vers -productVersion)　机型 $(sysctl -n hw.model)"

    printf "\n%b第二步 · EFI 备份%b\n" "$c_bold" "$c_reset"
    if ls -d "$HOME/Desktop/EFI备份_"* >/dev/null 2>&1; then
        ok "桌面已有备份：$(ls -d "$HOME/Desktop/EFI备份_"* | tail -1 | sed 's|.*/||')"
    else
        bad "桌面还没有 EFI 备份 —— 动手前先按 3"
        [ -z "$next" ] && next="3"
    fi

    printf "\n%b第三步 · 驱动%b\n" "$c_bold" "$c_reset"
    vram=$(vram_total); tgl=$(kext_ver AppleIntelTGLCompat)
    case "$vram" in
        *1536*|*2048*|*Dynamic*) ok "核显已加速：$vram" ;;
        *) if [ -n "$tgl" ]; then warn "驱动在跑但显存异常：${vram:-读不到}，按 1 复查"
           else bad "核显还没加速（显存 ${vram:-读不到}）—— 按 9"; [ -z "$next" ] && next="9"; fi ;;
    esac
    cur=$(cur_alcid)
    if has_output; then
        ok "声卡有输出设备（alcid：${cur:-默认}）"
    else
        bad "没有音频输出设备 —— 按 10 试 layout"; [ -z "$next" ] && next="10"
    fi
    hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
    if [ "$hm" = "0" ]; then
        ok "睡眠已设为纯内存挂起（hibernatemode 0）"
    else
        bad "hibernatemode=${hm:-读不到}，按 10 选 4 改成 0"; [ -z "$next" ] && next="10"
    fi

    printf "\n%b第四步 · 系统设置%b\n" "$c_bold" "$c_reset"
    tz=$(now_tz)
    if [ "$tz" = "Asia/Shanghai" ]; then
        ok "时区已是 Asia/Shanghai"
    else
        bad "时区是 ${tz:-读不到} —— 按 4 改成 Asia/Shanghai"; [ -z "$next" ] && next="4"
    fi

    printf "\n%b第五步 · 自检与存档%b\n" "$c_bold" "$c_reset"
    wifi=$(networksetup -listallhardwareports 2>/dev/null | grep -A2 "Wi-Fi" | grep "Device" | awk '{print $2}')
    if [ -n "$wifi" ] && ifconfig "$wifi" 2>/dev/null | grep -q "status: active"; then
        ok "Wi-Fi 已连接"
    else
        warn "Wi-Fi 未连接（接口 ${wifi:-未识别}）—— 系统设置里连个热点，或按 6 复查"
    fi
    if system_profiler SPBluetoothDataType 2>/dev/null | grep -q "Bluetooth Power: On"; then
        ok "蓝牙已开启"
    else
        warn "蓝牙开关没开 —— 控制中心打开，或按 6 复查"
    fi
    if ls "$HOME/Desktop/macOS诊断报告_"* >/dev/null 2>&1; then
        ok "桌面已有诊断报告"
    else
        warn "还没有诊断报告 —— 建议按 8 存一份"
    fi

    printf "\n%b结论%b\n" "$c_bold" "$c_reset"
    if [ -n "$next" ]; then
        printf "  ${c_bold}${c_yel}现在请按 %s${c_reset}\n" "$next"
    else
        ok "必做项全部完成，这台机器可以正常用了"
        info "想留档按 8；想复查驱动按 5"
    fi
    printf "\n  %b标准顺序%b：3 备份 → 1 看现状 → 9 显卡驱动 → 10 声卡电源 → 4 时间 → 6 自检 → 7 微调 → 8 存档\n" "$c_cyan" "$c_reset"
    pause_it
}

# ────────────────────────────── 主菜单
main_menu() {
    clear
    say "${c_bold}${c_cyan}"
    say "  ══════════════════════════════════════════════"
    say ""
    say "        macOS 装机助手   v$VERSION"
    say "        dynabook G83 / i5-1145G7 · 黑苹果收尾"
    say ""
    say "  ══════════════════════════════════════════════"
    say "${c_reset}"
    say "  当前：$(sw_vers -productVersion 2>/dev/null)　机型：$(sysctl -n hw.model 2>/dev/null)"
    printf "\n"
    say "  ${c_cyan}━━ 第一步 · 先看清现状 ━━${c_reset}"
    say "  ${c_bold}1${c_reset}) 系统概览与显卡加速检查"
    say "  ${c_bold}2${c_reset}) 磁盘布局（看双系统分区是否正确）"
    printf "\n"
    say "  ${c_cyan}━━ 第二步 · 先备份再动手 ━━${c_reset}"
    say "  ${c_bold}3${c_reset}) OpenCore EFI 检查 + 备份到桌面${c_yel}   ★必做${c_reset}"
    printf "\n"
    say "  ${c_cyan}━━ 第三步 · 装驱动 ━━${c_reset}"
    say "  ${c_bold}9${c_reset}) 装 Intel Xe 显卡驱动（前提检查 + 一键安装）"
    say "  ${c_bold}10${c_reset}) 声卡与电源（layout 试错 + 修睡眠）"
    printf "\n"
    say "  ${c_cyan}━━ 第四步 · 系统设置 ━━${c_reset}"
    say "  ${c_bold}4${c_reset}) 时间时区修复（双系统必做）"
    say "  ${c_bold}7${c_reset}) 常用系统调整"
    printf "\n"
    say "  ${c_cyan}━━ 第五步 · 自检与存档 ━━${c_reset}"
    say "  ${c_bold}6${c_reset}) 硬件功能自检（Wi-Fi/蓝牙/音频/电池）"
    say "  ${c_bold}5${c_reset}) 第三方 kext 加载情况"
    say "  ${c_bold}8${c_reset}) 生成诊断报告到桌面"
    printf "\n"
    say "  ${c_bold}11${c_reset}) ${c_yel}我该按哪个？${c_reset}（按当前状态直接给下一步）"
    say "  ${c_bold}0${c_reset}) 退出"
    printf "\n请选择 [0-11]："
}

while true; do
    main_menu
    read -r choice
    case "$choice" in
        1) show_overview ;;
        2) show_disk ;;
        3) check_efi ;;
        4) fix_time ;;
        5) show_kext ;;
        6) check_hw ;;
        7) tweaks ;;
        8) make_report ;;
        9) xe_graphics ;;
        10) sound_power ;;
        11) checklist ;;
        0) printf "\n收工。\n"; exit 0 ;;
        *) printf "\n${c_red}无效选项${c_reset}\n"; sleep 1 ;;
    esac
done