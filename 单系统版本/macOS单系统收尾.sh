#!/bin/bash
# macOS单系统收尾.sh —— 单盘只装 macOS 之后的收尾工具（v1.0.0）
# 适用：dynabook G83/HU、i5-1145G7、Iris Xe，整盘只装了 macOS，没有 Windows
# 用法：chmod +x 本文件 && ./macOS单系统收尾.sh

VERSION="1.0.0"
REPORT="$HOME/Desktop/macOS单系统诊断报告-$(date +%Y%m%d-%H%M).txt"

C_OK="\033[1;32m"; C_NO="\033[1;31m"; C_WARN="\033[1;33m"
C_T="\033[1;36m"; C_D="\033[0;37m"; C_0="\033[0m"

ok()   { printf "  ${C_OK}✔${C_0} %s\n" "$1"; }
no()   { printf "  ${C_NO}✘${C_0} %s\n" "$1"; }
warn() { printf "  ${C_WARN}!${C_0} %s\n" "$1"; }
info() { printf "  ${C_D}%s${C_0}\n" "$1"; }
line() { printf "${C_T}  ══════════════════════════════════════════════════════════${C_0}\n"; }

pause() { printf "\n按回车继续…"; read -r _; }

say_report() { echo "$1" >> "$REPORT"; }

banner() {
  clear
  printf "${C_T}\n"
  echo   "  ══════════════════════════════════════════════════"
  echo   ""
  echo   "     macOS 单系统收尾助手   v$VERSION"
  echo   "     dynabook G83 / i5-1145G7 · 整盘只装 macOS"
  echo   ""
  echo   "  ══════════════════════════════════════════════════"
  printf "${C_0}\n"
  printf "  机型：%s\n" "$(sysctl -n hw.model 2>/dev/null)"
  printf "  系统：%s\n" "$(sw_vers -productName 2>/dev/null) $(sw_vers -productVersion 2>/dev/null)"
  printf "  内核：%s\n\n" "$(uname -r)"
}

# ───────────────────────────────────────────── 1. 系统概览
show_overview() {
  banner
  line; echo "  ① 系统概览与显卡加速"; line
  say_report "=== 系统概览 ==="
  say_report "$(sw_vers 2>/dev/null)"
  say_report "$(system_profiler SPHardwareDataType 2>/dev/null | sed -n '1,25p')"
  info "型号：$(sysctl -n hw.model)"
  info "CPU ：$(sysctl -n machdep.cpu.brand_string 2>/dev/null)"
  info "内存：$(( $(sysctl -n hw.memsize) / 1073741824 )) GB"
  echo
  info "显卡："
  local gpu
  gpu="$(system_profiler SPDisplaysDataType 2>/dev/null)"
  echo "$gpu" | sed -n '1,14p' | sed 's/^/    /'
  say_report "--- 显卡 ---"; say_report "$gpu"

  echo
  if echo "$gpu" | grep -q "No Kext Loaded"; then
    no "显卡没有加载驱动（No Kext Loaded）"
    warn "去装 WhateverXe-Graphics-0.4.6.pkg，重启后再看"
  elif echo "$gpu" | grep -qi "1536 MB"; then
    ok "显存 1536 MB，加速已生效"
  elif echo "$gpu" | grep -qi "VRAM"; then
    warn "认到显卡但显存不是 1536 MB，检查 WhateverGreen 配置"
  else
    no "没读到显卡信息"
  fi

  echo
  info "Metal 支持："
  if system_profiler SPDisplaysDataType 2>/dev/null | grep -qi "Metal"; then
    system_profiler SPDisplaysDataType 2>/dev/null | grep -i "Metal" | sed 's/^ */    /'
    ok "Metal 已启用"
  else
    no "没检测到 Metal，多半是显卡没加速"
  fi
  pause
}

# ───────────────────────────────────────────── 2. 磁盘布局
show_disk() {
  banner
  line; echo "  ② 磁盘布局（判断是不是真的单系统）"; line
  diskutil list | sed 's/^/  /'
  say_report "=== diskutil list ==="; say_report "$(diskutil list)"

  echo
  local ntfs
  ntfs="$(diskutil list | grep -ci "Microsoft Basic Data" || true)"
  local win
  win="$(diskutil list | grep -ci "Windows" || true)"
  if [ "$ntfs" -gt 0 ] || [ "$win" -gt 0 ]; then
    warn "这块盘上还留着 Windows 相关分区（NTFS / Windows 卷）"
    warn "如果这正是你要的双系统，请改用「双系统版本」里的工具"
  else
    ok "没有 Windows 分区，是纯净的单系统布局"
  fi

  echo
  local rootdisk
  rootdisk="$(diskutil info / 2>/dev/null | awk -F: '/Part of Whole/{gsub(/ /,"",$2);print $2}')"
  if [ -n "$rootdisk" ]; then
    info "系统所在物理盘：$rootdisk"
    local espsize
    espsize="$(diskutil list "$rootdisk" | awk '/EFI/{print $4" "$5}')"
    info "ESP 分区：$espsize"
    if diskutil list "$rootdisk" | grep -q "EFI"; then
      ok "内置盘有 EFI 分区，可以写 OpenCore"
    else
      no "内置盘没有 EFI 分区，这不正常"
    fi
  fi

  echo
  info "挂载中的卷："
  ls -1 /Volumes 2>/dev/null | sed 's/^/    /'
  pause
}

# ───────────────────────────────────────────── 3. 写 EFI 进内置盘
find_efi_source() {
  local cand
  for cand in /Volumes/*/EFI /Volumes/*/efi; do
    [ -d "$cand" ] || continue
    if [ -f "$cand/OC/OpenCore.efi" ]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

install_efi() {
  banner
  line; echo "  ③ 把 OpenCore 写进内置盘（单系统必做）"; line
  echo "  装完 macOS 后，内置盘那个 200 MB 的 EFI 分区是空的，"
  echo "  OpenCore 只在 U 盘上。不把它拷进去，拔掉 U 盘就开不了机。"
  echo

  local src
  if ! src="$(find_efi_source)"; then
    no "没在 /Volumes 下找到带 OC/OpenCore.efi 的 EFI"
    warn "请插上那块启动 U 盘（EFI 分区会自动挂载成 /Volumes/EFI）"
    warn "或者在访达里双击挂载 U 盘的 EFI 分区后再进来"
    pause
    return
  fi
  ok "EFI 来源：$src"
  info "OpenCore 版本文件：$(ls -lh "$src/OC/OpenCore.efi" | awk '{print $5}')"

  if [ ! -f "$src/BOOT/BOOTx64.efi" ]; then
    warn "来源里缺 BOOT/BOOTx64.efi，部分主板会扫不到启动项"
  fi

  local rootdisk espdev
  rootdisk="$(diskutil info / 2>/dev/null | awk -F: '/Part of Whole/{gsub(/ /,"",$2);print $2}')"
  if [ -z "$rootdisk" ]; then
    no "读不到系统盘编号，退出"; pause; return
  fi
  espdev="$(diskutil list "$rootdisk" | awk '/EFI/{print $NF}' | head -1)"
  if [ -z "$espdev" ]; then
    no "内置盘上没找到 EFI 分区"; pause; return
  fi
  info "目标 ESP：$espdev（内置盘 $rootdisk）"

  echo
  printf "  确认把 OpenCore 写入 %s ？[y/N] " "$espdev"
  read -r ans
  case "$ans" in y|Y) ;; *) echo "  已取消"; pause; return ;; esac

  local srcev
  srcev="$(df "$src" 2>/dev/null | tail -1 | awk '{print $1}')"

  diskutil mount "$espdev" >/dev/null 2>&1
  local esp
  esp="$(mount | awk -v d="/dev/$espdev" '$1==d {sub(/^.* on /,""); sub(/ \(.*/,""); print}' | head -1)"
  if [ -z "$esp" ]; then
    no "挂载失败：$espdev"
    warn "手工试一次：sudo diskutil mount $espdev"
    pause; return
  fi
  ok "已挂载到 $esp"

  # 关键防呆：挂上去的必须不是 U 盘自己，否则会把 EFI 拷到自己身上
  if [ -n "$srcev" ] && [ "$srcev" = "/dev/$espdev" ]; then
    no "定位到的 EFI 就是 U 盘本身（$espdev），不是内置盘"
    warn "请先确认内置盘的 EFI 分区编号（第 2 项里能看），再重试"
    diskutil unmount "$espdev" >/dev/null 2>&1
    pause; return
  fi

  if [ -d "$esp/EFI" ] && [ -n "$(ls -A "$esp/EFI" 2>/dev/null)" ]; then
    local bk="$HOME/Desktop/EFI-旧备份-$(date +%Y%m%d-%H%M)"
    echo "  发现原有 EFI，先备份到 $bk"
    mkdir -p "$bk"
    cp -R "$esp/EFI" "$bk/" 2>/dev/null && ok "旧 EFI 已备份：$bk" || warn "备份失败（继续）"
  fi

  echo "  正在拷贝…"
  mkdir -p "$esp/EFI"
  if cp -R "$src/." "$esp/EFI/" 2>/dev/null; then
    ok "拷贝完成"
  else
    warn "直接拷贝有权限问题，改用 sudo 重试"
    sudo mkdir -p "$esp/EFI" && sudo cp -R "$src/." "$esp/EFI/" || { no "拷贝失败"; pause; return; }
    ok "拷贝完成（sudo）"
  fi

  echo
  if [ -f "$esp/EFI/OC/OpenCore.efi" ]; then ok "校验 EFI/OC/OpenCore.efi 存在"; else no "缺 EFI/OC/OpenCore.efi"; fi
  if [ -f "$esp/EFI/BOOT/BOOTx64.efi" ]; then ok "校验 EFI/BOOT/BOOTx64.efi 存在"; else warn "缺 EFI/BOOT/BOOTx64.efi"; fi
  if [ -f "$esp/EFI/OC/config.plist" ]; then ok "校验 EFI/OC/config.plist 存在"; else no "缺 config.plist"; fi

  local sn mlb
  sn="$(plutil -extract PlatformInfo.Generic.SystemSerialNumber raw "$esp/EFI/OC/config.plist" 2>/dev/null)"
  mlb="$(plutil -extract PlatformInfo.Generic.MLB raw "$esp/EFI/OC/config.plist" 2>/dev/null)"
  if [ -n "$sn" ] && [ "$sn" != "000000000000" ]; then ok "三码：SN=$sn"; else warn "三码里 SN 为空，iCloud / App Store 会异常"; fi
  [ -n "$mlb" ] && info "MLB=$mlb"

  echo
  echo "  设置启动盘（bless）…"
  sudo bless --mount "$esp" --setBoot --file "$esp/EFI/OC/OpenCore.efi" 2>/dev/null \
    && ok "bless 成功（指向 OC/OpenCore.efi）" \
    || warn "bless 第一种方式没成功，再试 BOOT/BOOTx64.efi"
  if [ -f "$esp/EFI/BOOT/BOOTx64.efi" ]; then
    sudo bless --folder "$esp/EFI/BOOT" --file "$esp/EFI/BOOT/BOOTx64.efi" --setBoot 2>/dev/null \
      && ok "bless 成功（指向 BOOT/BOOTx64.efi）" || warn "bless 仍未成功，进 BIOS 手动把 OpenCore 调到第一位"
  fi

  echo
  info "当前启动盘：$(nvram -p 2>/dev/null | grep -i efi-boot-device | head -1)"
  say_report "=== 写 EFI 到 $espdev ==="
  say_report "来源：$src"
  say_report "目标：$esp/EFI"

  echo
  ok "这一步做完了"
  echo "  接下来：关机 → 拔掉 U 盘 → 开机。能自己进 OpenCore 就彻底成了。"
  echo "  如果直接进不去：F2 进 BIOS，把 UEFI OS / OpenCore 调到 Boot 第一位。"
  pause
}

# ───────────────────────────────────────────── 4. 时间与时区
show_time() {
  banner
  line; echo "  ④ 时间与时区"; line
  info "本地时间：$(date)"
  info "时区：$(systemsetup -gettimezone 2>/dev/null || readlink /etc/localtime)"
  info "UTC ：$(date -u)"
  echo
  warn "单系统不需要 RealTimeIsUniversal 那条注册表补丁 —— 那是给 Windows 用的"
  info "直接改：系统设置 → 通用 → 日期与时间 → 时区选 Asia/Shanghai"
  echo
  printf "  要现在设成 Asia/Shanghai 吗？[y/N] "
  read -r ans
  case "$ans" in
    y|Y)
      sudo systemsetup -settimezone Asia/Shanghai 2>/dev/null && ok "时区已设为 Asia/Shanghai" || warn "设置失败，用图形界面改"
      sudo systemsetup -setusingnetworktime on 2>/dev/null && ok "已开启网络对时" || warn "开启网络对时失败"
      ;;
    *) echo "  已跳过" ;;
  esac
  pause
}

# ───────────────────────────────────────────── 5. kext
show_kext() {
  banner
  line; echo "  ⑤ 第三方 kext 加载情况"; line
  local list="Lilu AppleALC WhateverGreen VirtualSMC SMCBatteryManager SMCProcessor SMCSuperIO USBToolBox IntelBluetoothFirmware AirportItlwm itlwm CPUFriend RestrictEvents"
  for k in $list; do
    if kmutil showloaded 2>/dev/null | grep -qi "$k"; then
      ok "$k"
    else
      info "$k  — 未加载"
    fi
  done
  echo
  say_report "=== kmutil showloaded ==="
  say_report "$(kmutil showloaded 2>/dev/null)"
  info "完整列表见报告文件"
  pause
}

# ───────────────────────────────────────────── 6. 硬件自检
show_hardware() {
  banner
  line; echo "  ⑥ 硬件功能自检"; line

  echo "  Wi-Fi："
  if networksetup -listallhardwareports 2>/dev/null | grep -qi "Wi-Fi"; then ok "系统里认到 Wi-Fi 网卡"; else no "没认到 Wi-Fi 网卡"; fi
  if ifconfig 2>/dev/null | grep -q "^en0"; then info "en0 状态：$(ifconfig en0 2>/dev/null | grep 'status:' | awk '{print $2}')"; fi

  echo
  echo "  蓝牙："
  if system_profiler SPBluetoothDataType 2>/dev/null | grep -q "Bluetooth"; then ok "蓝牙控制器存在"; else no "没检测到蓝牙"; fi
  system_profiler SPBluetoothDataType 2>/dev/null | sed -n '/State/,+3p' | sed 's/^/    /' | head -6

  echo
  echo "  音频："
  if system_profiler SPAudioDataType 2>/dev/null | grep -qi "Output"; then ok "有音频输出设备"; else no "没有音频输出，检查 AppleALC 与 layout-id"; fi
  system_profiler SPAudioDataType 2>/dev/null | grep -E "^\s{8}[A-Za-z].*:$" | sed 's/^ */    /' | head -6

  echo
  echo "  电池："
  if pmset -g batt 2>/dev/null | grep -qi "InternalBattery"; then ok "识别到内置电池"; else no "没识别到电池（检查 SMCBatteryManager）"; fi
  pmset -g batt 2>/dev/null | tail -1 | sed 's/^/    /'

  echo
  echo "  亮度 / 睡眠："
  info "当前亮度档：$(ioreg -c AppleBacklightDisplay 2>/dev/null | grep -m1 brightness | sed 's/.*= //')"
  if pmset -g 2>/dev/null | grep -q "hibernatemode"; then ok "电源管理可用"; fi

  echo
  say_report "=== 硬件自检 ==="
  say_report "$(system_profiler SPBluetoothDataType SPAudioDataType 2>/dev/null | head -60)"
  pause
}

# ───────────────────────────────────────────── 7. 报告
make_report() {
  banner
  line; echo "  ⑦ 生成诊断报告"; line
  mkdir -p "$(dirname "$REPORT")"
  {
    echo "macOS 单系统诊断报告"
    echo "生成时间：$(date)"
    echo "机型：$(sysctl -n hw.model)"
    echo
    echo "=== sw_vers ==="; sw_vers
    echo
    echo "=== 硬件 ==="; system_profiler SPHardwareDataType
    echo
    echo "=== 显卡 ==="; system_profiler SPDisplaysDataType
    echo
    echo "=== 磁盘 ==="; diskutil list
    echo
    echo "=== kext ==="; kmutil showloaded
    echo
    echo "=== 音频 ==="; system_profiler SPAudioDataType
    echo
    echo "=== 蓝牙 ==="; system_profiler SPBluetoothDataType
    echo
    echo "=== NVRAM 启动项 ==="; nvram -p | grep -i "efi-boot"
    echo
    echo "=== ESP 内容 ==="
    local rd esp
    rd="$(diskutil info / | awk -F: '/Part of Whole/{gsub(/ /,"",$2);print $2}')"
    esp="$(diskutil list "$rd" 2>/dev/null | awk '/EFI/{print $NF}' | head -1)"
    diskutil mount "$esp" >/dev/null 2>&1
    ls -la /Volumes/EFI/EFI 2>/dev/null
    find /Volumes/EFI/EFI -maxdepth 2 -type f 2>/dev/null | head -40
  } > "$REPORT" 2>&1
  ok "报告已生成："
  echo "  $REPORT"
  echo
  info "把这个文件拖进对话，我就能看到全部细节"
  pause
}

# ───────────────────────────────────────────── 主循环
while true; do
  banner
  echo "  1) 系统概览与显卡加速检查"
  echo "  2) 磁盘布局（判断是不是真的单系统）"
  echo "  3) 把 OpenCore EFI 写进内置盘  ★ 单系统必做"
  echo "  4) 时间与时区"
  echo "  5) 第三方 kext 加载情况"
  echo "  6) 硬件自检（Wi-Fi/蓝牙/音频/电池）"
  echo "  7) 生成诊断报告到桌面"
  echo "  0) 退出"
  echo
  printf "请选择 [0-7]："
  read -r choice
  case "$choice" in
    1) show_overview ;;
    2) show_disk ;;
    3) install_efi ;;
    4) show_time ;;
    5) show_kext ;;
    6) show_hardware ;;
    7) make_report ;;
    0) echo "收工。"; exit 0 ;;
    *) echo "  只有 0-7。"; sleep 1 ;;
  esac
done