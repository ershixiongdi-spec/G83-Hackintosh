#!/bin/bash
# ============================================================
#  macOS装机助手 v1.0.0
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

VERSION="1.0.0"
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
        warn "显存信息异常，检查 device-id 与 framebuffer（AAPL,ig-platform-id）"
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

    local esp
    esp=$(diskutil list | grep -i "EFI" | head -1 | awk '{print $NF}')
    if [ -z "$esp" ]; then
        bad "没找到 EFI 分区"
        pause_it; return
    fi
    info "EFI 分区：$esp"
    diskutil mount "$esp" >/dev/null 2>&1
    if [ ! -d /Volumes/EFI/EFI ]; then
        bad "挂载失败，没看到 /Volumes/EFI/EFI"
        pause_it; return
    fi
    ok "已挂载到 /Volumes/EFI"

    printf "\n%bEFI 目录内容%b\n" "$c_bold" "$c_reset"
    ls -1 /Volumes/EFI/EFI | sed 's/^/  /'

    if [ -f /Volumes/EFI/EFI/OC/OpenCore.efi ]; then
        ok "OpenCore.efi 存在"
        local ver
        ver=$(strings /Volumes/EFI/EFI/OC/OpenCore.efi 2>/dev/null | grep -m1 -o "REL-[0-9]*-[0-9]*-[0-9]*")
        [ -n "$ver" ] && info "版本标记：$ver"
    else
        bad "缺少 OpenCore.efi，引导可能损坏"
    fi

    local bootx
    bootx=$(ls /Volumes/EFI/EFI/BOOT/ 2>/dev/null | head -3 | tr '\n' ' ')
    info "BOOT 目录：$bootx"

    for k in Lilu WhateverGreen VirtualSMC AppleALC; do
        if [ -f "/Volumes/EFI/EFI/OC/Kexts/$k.kext/Contents/MacOS/$k" ]; then
            ok "kext 存在：$k"
        else
            warn "kext 缺失：$k"
        fi
    done

    printf "\n是否把整个 EFI 备份到桌面？(y/N) "
    read -r ans
    if [ "$ans" = "y" ] || [ "$ans" = "Y" ]; then
        local dst="$HOME/Desktop/EFI备份_$(date +%Y%m%d_%H%M)"
        cp -R /Volumes/EFI/EFI "$dst" 2>/dev/null
        if [ -d "$dst" ]; then
            ok "已备份到：$dst"
        else
            bad "备份失败"
        fi
    fi
    pause_it
}

# ────────────────────────────── 4. 时间与时区
fix_time() {
    head1 "四、时间与时区（双系统必做）"
    info "当前时区：$(systemsetup -gettimezone 2>/dev/null | sed 's/Time Zone: //')"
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
    check_kext_one "as.vit9696.Lilu"            "Lilu（所有补丁的地基）"
    check_kext_one "as.vit9696.WhateverGreen"   "WhateverGreen（核显）"
    check_kext_one "as.vit9696.VirtualSMC"      "VirtualSMC（传感器/电源）"
    check_kext_one "as.vit9696.AppleALC"        "AppleALC（声卡）"
    check_kext_one "com.khronokernel.FeatureUnlock" "FeatureUnlock（可选）"
    check_kext_one "itlwm"                      "itlwm（Intel 无线网卡）"
    pause_it
}

check_kext_one() {
    if kextstat 2>/dev/null | grep -q "$1"; then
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
            ok "Wi-Fi 已连接"
        else
            warn "Wi-Fi 未连接（也可能是没接热点）"
        fi
    else
        bad "没找到 Wi-Fi 接口，Intel 网卡驱动（AirportItlwm/itlwm）可能没装上"
    fi

    printf "\n%b蓝牙%b\n" "$c_bold" "$c_reset"
    if system_profiler SPBluetoothDataType 2>/dev/null | grep -q "Bluetooth Power: On"; then
        ok "蓝牙已开启"
    else
        warn "蓝牙未开启或不可用（检查 IntelBluetoothFirmware + BlueToolFixup）"
    fi

    printf "\n%b音频%b\n" "$c_bold" "$c_reset"
    system_profiler SPAudioDataType 2>/dev/null | grep -E "Default Output|Output Channels|:" | head -8 | sed 's/^/  /'

    printf "\n%b电池%b\n" "$c_bold" "$c_reset"
    if pmset -g batt 2>/dev/null | grep -q "InternalBattery"; then
        ok "$(pmset -g batt | grep InternalBattery | sed 's/.*InternalBattery[^0-9]*//')"
    else
        warn "读不到内置电池，检查 EC 相关补丁"
    fi

    printf "\n%b亮度与睡眠%b\n" "$c_bold" "$c_reset"
    info "当前亮度：$(brightness 2>/dev/null || echo '需安装 brightness 工具')"
    info "睡眠设置："
    pmset -g 2>/dev/null | grep -E "sleep|hibernate" | sed 's/^/    /'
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
        if [ -d /Volumes/EFI/EFI ]; then
            find /Volumes/EFI/EFI -maxdepth 2 | head -60
        else
            echo "EFI 未挂载（可先执行第 3 项）"
        fi
    } > "$f" 2>&1
    ok "报告已保存：$f"
    info "大小：$(du -h "$f" | awk '{print $1}')"
    printf "\n把这个文件拖进对话，就能据此判断缺什么驱动。\n"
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
    say "  ${c_bold}1${c_reset}) 系统概览与显卡加速检查"
    say "  ${c_bold}2${c_reset}) 磁盘布局（看双系统分区是否正确）"
    say "  ${c_bold}3${c_reset}) OpenCore EFI 检查 + 备份到桌面"
    say "  ${c_bold}4${c_reset}) 时间时区修复（双系统必做）"
    say "  ${c_bold}5${c_reset}) 第三方 kext 加载情况"
    say "  ${c_bold}6${c_reset}) 硬件功能自检（Wi-Fi/蓝牙/音频/电池）"
    say "  ${c_bold}7${c_reset}) 常用系统调整"
    say "  ${c_bold}8${c_reset}) 生成诊断报告到桌面"
    say "  ${c_bold}0${c_reset}) 退出"
    printf "\n请选择 [0-8]："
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
        0) printf "\n收工。\n"; exit 0 ;;
        *) printf "\n${c_red}无效选项${c_reset}\n"; sleep 1 ;;
    esac
done