#!/bin/bash
# macOS单系统收尾.sh —— 单盘只装 macOS 之后的收尾工具（v1.3.0）
# 适用：dynabook G83/HU、i5-1145G7、Iris Xe，整盘只装了 macOS，没有 Windows
# 用法：chmod +x 本文件 && ./macOS单系统收尾.sh

VERSION="1.3.0"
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

# ───────────────────────────────────────────── 8. Intel Xe 显卡驱动
XE_VER="0.4.6"
XE_PKG_URL="https://github.com/b00t0x/WhateverXe-Graphics/releases/download/v${XE_VER}/WhateverXe-Graphics-${XE_VER}.pkg"
XE_ANCHOR_TGZ="https://codeload.github.com/b00t0x/AMFIAnchor/tar.gz/refs/heads/main"

bootargs_now() { nvram -p 2>/dev/null | grep -m1 '^boot-args' | awk '{$1=""; sub(/^[[:space:]]*/,""); print}'; }
csr_bytes()    { nvram -p 2>/dev/null | grep -m1 'csr-active-config' | awk '{print $2}' | tr -d '%' | tr 'A-Z' 'a-z'; }
kext_ver()     { kextstat 2>/dev/null | grep -i "$1" | head -1 | sed -n 's/.*(\([0-9][0-9.]*\)).*/\1/p'; }
vram_total()   { system_profiler SPDisplaysDataType 2>/dev/null | grep -i "VRAM" | head -1 | sed 's/.*: *//'; }
efi_strings()  {
  plutil -convert xml1 -o - "$1/EFI/OC/config.plist" 2>/dev/null \
    | grep -o '<string>[^<]*</string>' | sed 's/<[^>]*>//g' | grep -i "$2"
}

# 单系统只有一块盘，直接找含 OpenCore 的那个 EFI 分区
ensure_esp() {
  local id mp
  for id in $(diskutil list 2>/dev/null | awk '/EFI/ && $NF ~ /^disk[0-9]+s[0-9]+$/ {print $NF}' | sort -u); do
    mp=$(diskutil info "$id" 2>/dev/null | sed -n 's/^[[:space:]]*Mount Point:[[:space:]]*//p' | head -1)
    if [ -z "$mp" ] || [ "$mp" = "Not mounted" ]; then
      sudo diskutil mount "$id" >/dev/null 2>&1
      mp=$(diskutil info "$id" 2>/dev/null | sed -n 's/^[[:space:]]*Mount Point:[[:space:]]*//p' | head -1)
    fi
    if [ -n "$mp" ] && [ "$mp" != "Not mounted" ] && [ -f "$mp/EFI/OC/OpenCore.efi" ]; then
      printf '%s' "$mp"; return 0
    fi
  done
  return 1
}

xe_graphics() {
  banner
  line; echo "  ⑧ Intel Xe 显卡驱动（WhateverXe Graphics）"; line
  info "目标：显存从 7 MB 变成 1536 MB，Metal 可用"
  info "装在 /Library，不碰 EFI，装错可用 uninstall.sh 卸掉"

  echo
  local vram wx lilu tgl
  vram=$(vram_total); wx=$(kext_ver WhateverXe); lilu=$(kext_ver Lilu); tgl=$(kext_ver AppleIntelTGLCompat)
  info "系统：macOS $(sw_vers -productVersion) ($(sw_vers -buildVersion))"
  info "显存：${vram:-读不到}"
  info "Lilu：${lilu:-未加载}　WhateverXe：${wx:-未加载}　TGLCompat：${tgl:-未加载}"

  case "$(sw_vers -productVersion)" in
    15.8*) ok "版本在支持范围（Sequoia 15.8.x）" ;;
    *)     warn "官方只保证 15.8.x，当前 $(sw_vers -productVersion)" ;;
  esac

  if [ -n "$tgl" ]; then
    ok "已经装过（TGLCompat $tgl 已加载）"
    warn "显存还是 7 MB 的话，问题在 boot-args 或 SIP"
    pause; return
  fi
  if [ -z "$wx" ]; then no "WhateverXe 没加载，先解决这个"; pause; return; fi

  sudo -v || { no "没拿到管理员权限"; pause; return; }

  local espmp kexts problems inj_kext inj_cfg ba ba_ok csr
  if ! espmp=$(ensure_esp); then
    no "EFI 挂不上，先跑第 3 项"; pause; return
  fi
  info "EFI：$espmp"

  kexts="$espmp/EFI/OC/Kexts"; problems=0
  echo; echo "  装包前的前提检查（缺一项都别装）："

  [ -d "$kexts/WhateverGreen.kext" ] && { no "有 WhateverGreen.kext，与 WhateverXe 互斥，先删"; problems=$((problems+1)); } || ok "无 WhateverGreen 干扰"
  [ -d "$kexts/AMFIAnchor.kext" ]   && ok "AMFIAnchor.kext 在位" || { no "缺 AMFIAnchor.kext"; problems=$((problems+1)); }

  inj_kext=""
  for k in AMFIAnchorInjector WhateverXeAnchor AMFIAnchorInjectorXe; do
    [ -d "$kexts/$k.kext" ] && { inj_kext="$k.kext"; break; }
  done
  if [ -n "$inj_kext" ]; then ok "信任锚点：$inj_kext"
  else no "缺 AMFIAnchorInjector.kext，装完驱动系统不认签名"; problems=$((problems+1)); fi

  inj_cfg=$(efi_strings "$espmp" "Injector" | grep -i '\.kext' | tr '\n' ' ')
  [ -z "$inj_cfg" ] && inj_cfg=$(efi_strings "$espmp" "Anchor" | grep -i '\.kext' | grep -v '^AMFIAnchor\.kext$' | tr '\n' ' ')
  if [ -n "$inj_cfg" ]; then ok "Kernel → Add 已登记：$(printf '%s' "$inj_cfg" | cut -c1-50)"
  else no "config.plist 的 Kernel → Add 里没登记锚点"; problems=$((problems+1)); fi

  ba=$(bootargs_now); ba_ok=1
  if [ -z "$ba" ]; then no "boot-args 是空的，需要 -allow3d -disablegfxfirmware"; ba_ok=0; problems=$((problems+1))
  else
    info "boot-args：$ba"
    printf '%s' "$ba" | grep -q -- "-allow3d" || { no "缺 -allow3d"; ba_ok=0; problems=$((problems+1)); }
    printf '%s' "$ba" | grep -q -- "-disablegfxfirmware" || { no "缺 -disablegfxfirmware"; ba_ok=0; problems=$((problems+1)); }
  fi

  csr=$(csr_bytes)
  if [ "$csr" = "03080000" ]; then ok "SIP = 03080000（0x803）"
  else no "csr-active-config 是 ${csr:-未设置}，要 03080000"; problems=$((problems+1)); fi

  echo
  if [ "$problems" -gt 0 ]; then
    no "有 $problems 项不满足，先补再装"
    [ "$ba_ok" != "1" ] && info "补 boot-args：config.plist → NVRAM → 7C436110-... 的 boot-args 加 -allow3d -disablegfxfirmware"
    [ "$csr" != "03080000" ] && info "补 SIP：同一处 csr-active-config 改成 03080000"
    if [ -z "$inj_kext" ] || [ -z "$inj_cfg" ]; then
      info "补锚点：github.com/b00t0x/AMFIAnchor → Injectors/AMFIAnchorInjector.kext 放进 EFI/OC/Kexts，"
      info "        再在 Kernel → Add 加一条（ExecutablePath 空、PlistPath Contents/Info.plist、MinKernel 20.0.0、MaxKernel 25.99.99）"
      printf "  要自动补齐锚点这一项吗？[y/N] "; read -r ans
      case "$ans" in y|Y) xe_fix_injector "$espmp" ;; esac
    fi
    pause; return
  fi

  ok "前提全部满足"
  info "$XE_PKG_URL"
  printf "  现在下载并安装？[y/N] "; read -r ans
  case "$ans" in y|Y) ;; *) info "已取消，未做任何改动"; pause; return ;; esac

  local pkg="/tmp/WhateverXe-Graphics-${XE_VER}.pkg"
  info "下载中…"
  curl -L --fail --progress-bar -o "$pkg" "$XE_PKG_URL" || { no "下载失败，用浏览器打开上面的地址下"; pause; return; }
  ok "已下载 $(du -h "$pkg" | awk '{print $1}')"
  if sudo installer -pkg "$pkg" -target /; then
    ok "安装成功"
    warn "必须重启才生效"
    info "重启后按 1 看：显存 1536 MB、Metal 有值才算成"
    printf "  马上重启？[y/N] "; read -r r
    case "$r" in y|Y) sudo shutdown -r now ;; *) info "记得自己重启" ;; esac
  else
    no "安装失败，看日志："
    sudo tail -n 30 /var/log/install.log 2>/dev/null | sed 's/^/    /'
  fi
  pause
}

xe_fix_injector() {
  local espmp="$1" kexts tmpd src cfg bak pb cnt
  kexts="$espmp/EFI/OC/Kexts"; cfg="$espmp/EFI/OC/config.plist"
  [ -d "$kexts" ] && [ -f "$cfg" ] || { no "EFI 结构不对，找不到 Kexts 或 config.plist"; return; }

  if [ ! -d "$kexts/AMFIAnchorInjector.kext" ]; then
    tmpd=$(mktemp -d)
    info "下载 AMFIAnchor 仓库…"
    if ! curl -L --fail -o "$tmpd/a.tgz" "$XE_ANCHOR_TGZ"; then
      no "下载失败，手动从 github.com/b00t0x/AMFIAnchor 的 Injectors 目录拷"; rm -rf "$tmpd"; return
    fi
    tar -xzf "$tmpd/a.tgz" -C "$tmpd" 2>/dev/null
    src=$(find "$tmpd" -maxdepth 4 -type d -name "AMFIAnchorInjector.kext" 2>/dev/null | head -1)
    [ -z "$src" ] && { no "包里没找到 AMFIAnchorInjector.kext"; rm -rf "$tmpd"; return; }
    cp -R "$src" "$kexts/" && ok "已放入 EFI/OC/Kexts/AMFIAnchorInjector.kext"
    rm -rf "$tmpd"
  else
    ok "AMFIAnchorInjector.kext 已在位"
  fi

  bak="$espmp/EFI/OC/config.plist.bak_$(date +%Y%m%d_%H%M)"
  cp "$cfg" "$bak" 2>/dev/null || { no "备份失败，不动 config.plist"; return; }
  cp "$cfg" "$HOME/Desktop/config.plist.$(date +%Y%m%d_%H%M).bak" 2>/dev/null
  info "已备份：$bak"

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
    ok "Kernel → Add 已加上 AMFIAnchorInjector.kext（第 $cnt 位）"
    info "重启一次让 injector 生效，再回来按 8 装驱动"
  else
    cp "$bak" "$cfg" 2>/dev/null
    no "自动改没成功，已还原，系统不受影响"
    info "手动：ProperTree 打开 config.plist，照着 AMFIAnchor 那条复制一条改 BundlePath"
  fi
}

# ───────────────────────────────────────────── 9. 声卡与电源
ALC_LIST="3 11 13 21 28 30 66 69 77 99"

cur_alcid() { bootargs_now | grep -o 'alcid=[0-9]*' | head -1 | cut -d= -f2; }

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

codec_name() {
  case "$1" in
    *10ec0256*|*0256*) echo "ALC256" ;;
    *10ec0257*|*0257*) echo "ALC257" ;;
    *10ec0236*|*0236*) echo "ALC236" ;;
    *10ec0295*|*0295*) echo "ALC295" ;;
    *10ec0898*|*10ec0899*) echo "ALC898/899" ;;
    *) echo "未知" ;;
  esac
}

has_output() { system_profiler SPAudioDataType 2>/dev/null | grep -q "Default Output Device: Yes"; }

play_test() {
  local f
  for f in /System/Library/Sounds/Glass.aiff /System/Library/Sounds/Ping.aiff; do
    [ -f "$f" ] && afplay "$f" 2>/dev/null && return 0
  done
  return 1
}

set_alcid() {
  local id="$1" espmp cfg bak pb key cur new
  if ! espmp=$(ensure_esp); then no "EFI 挂不上，先跑第 3 项"; return 1; fi
  cfg="$espmp/EFI/OC/config.plist"; [ -f "$cfg" ] || { no "找不到 config.plist"; return 1; }
  pb=/usr/libexec/PlistBuddy
  key="7C436110-AB2A-4BBB-A880-FE41995C9F82"
  cur=$("$pb" -c "Print :NVRAM:Add:$key:boot-args" "$cfg" 2>/dev/null)
  [ -z "$cur" ] && { no "config.plist 里没读到 boot-args"; return 1; }
  case "$cur" in
    *alcid=*) new=$(printf '%s' "$cur" | sed -E "s/alcid=[0-9]+/alcid=${id}/") ;;
    *)        new="$cur alcid=${id}" ;;
  esac
  [ "$new" = "$cur" ] && { ok "已经是 alcid=${id}"; return 0; }
  bak="$espmp/EFI/OC/config.plist.bak_$(date +%Y%m%d_%H%M)"
  cp "$cfg" "$bak" 2>/dev/null || { no "备份失败，不动它"; return 1; }
  "$pb" -c "Set :NVRAM:Add:$key:boot-args $new" "$cfg" >/dev/null 2>&1
  if plutil -lint "$cfg" >/dev/null 2>&1 && plutil -convert xml1 -o - "$cfg" 2>/dev/null | grep -q "alcid=${id}"; then
    ok "boot-args 已改成 alcid=${id}，重启生效"
    return 0
  fi
  cp "$bak" "$cfg" 2>/dev/null
  no "写入失败，已还原"
  return 1
}

sound_power() {
  banner
  line; echo "  ⑨ 声卡与电源"; line
  sudo -v || { no "没拿到管理员权限"; pause; return; }

  local raw name cur hm
  raw=$(codec_hex | tr '\n' ' ')
  if [ -n "$raw" ]; then
    info "codec 编号（十六进制）：$raw"
    name=$(codec_name "$raw")
    [ "$name" = "未知" ] && warn "没认出型号，看上面的编号" || ok "识别为 Realtek $name"
  else
    warn "读不到 HDA codec"
  fi

  cur=$(cur_alcid)
  info "当前 alcid：${cur:-未设置（用 AppleALC 默认 layout）}"
  if has_output; then ok "有默认输出设备"; else no "没有输出设备，layout-id 不对"; fi

  hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
  info "hibernatemode：${hm:-读不到}"
  [ "$hm" = "3" ] && warn "3 容易唤醒黑屏，建议改 0"

  while true; do
    echo
    echo "  1) 播一声测试音"
    echo "  2) 指定 layout-id"
    echo "  3) 自动试下一个 layout"
    echo "  4) 修睡眠（hibernatemode 0）"
    echo "  0) 返回"
    printf "请选择 [0-4]："
    read -r c
    case "$c" in
      1) if play_test && has_output; then ok "已播放，听到即正常"; else warn "没输出设备，换 layout 才会响"; fi ;;
      2) printf "可选：%s\n输入 layout-id（回车取消）：" "$ALC_LIST"; read -r lid
         [ -z "$lid" ] && { info "已取消"; continue; }
         case "$lid" in *[!0-9]*) warn "只能输数字"; continue ;; esac
         set_alcid "$lid" ;;
      3) local next="" i hit=0
         for i in $ALC_LIST; do
           [ "$hit" = "1" ] && { next="$i"; break; }
           [ "$i" = "$cur" ] && hit=1
         done
         [ -z "$next" ] && next=$(echo "$ALC_LIST" | awk '{print $1}')
         info "下一个候选：$next"; set_alcid "$next"
         printf "现在重启去试？[y/N] "; read -r rr
         case "$rr" in y|Y) sudo shutdown -r now ;; *) info "重启后按 1 看输出设备" ;; esac ;;
      4) sudo pmset -a hibernatemode 0 standby 0 autopoweroff 0 >/dev/null 2>&1
         hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
         [ "$hm" = "0" ] && ok "已改为 hibernatemode 0" || no "改不动" ;;
      0) return ;;
      *) warn "无效选项" ;;
    esac
  done
}

# ───────────────────────────────────────────── 10. 我该按哪个
now_tz() { readlink /etc/localtime 2>/dev/null | sed 's|.*zoneinfo/||'; }

checklist() {
  banner
  line; echo "  ⑩ 我该按哪个？（按当前状态给下一步）"; line
  info "按装机顺序分五步，第一条打 ✘ 的就是你现在该按的"
  local vram tgl hm tz wifi next cur
  next=""

  echo; echo "  第一步 · 了解现状"
  ok "已进桌面：macOS $(sw_vers -productVersion)"

  echo; echo "  第二步 · 引导"
  if [ -f /Volumes/EFI/EFI/OC/OpenCore.efi ] || [ -f "$(ensure_esp 2>/dev/null)/EFI/OC/OpenCore.efi" ]; then
    ok "内置盘 EFI 里已有 OpenCore"
  else
    no "EFI 里没找到 OpenCore —— 按 3 写入"; [ -z "$next" ] && next="3"
  fi

  echo; echo "  第三步 · 驱动"
  vram=$(vram_total); tgl=$(kext_ver AppleIntelTGLCompat); cur=$(cur_alcid)
  case "$vram" in
    *1536*|*2048*|*Dynamic*) ok "核显已加速：$vram" ;;
    *) if [ -n "$tgl" ]; then warn "显存异常：${vram:-读不到}，按 1 复查"
       else no "核显还没加速（显存 ${vram:-读不到}）—— 按 8"; [ -z "$next" ] && next="8"; fi ;;
  esac
  if has_output; then ok "声卡有输出设备（alcid：${cur:-默认}）"
  else no "没有音频输出设备 —— 按 9 试 layout"; [ -z "$next" ] && next="9"; fi
  hm=$(pmset -g 2>/dev/null | awk '/hibernatemode/{print $2}')
  if [ "$hm" = "0" ]; then ok "睡眠已设为纯内存挂起"
  else no "hibernatemode=${hm:-读不到}，按 9 选 4 改成 0"; [ -z "$next" ] && next="9"; fi

  echo; echo "  第四步 · 系统设置"
  tz=$(now_tz)
  if [ "$tz" = "Asia/Shanghai" ]; then ok "时区已是 Asia/Shanghai"
  else no "时区是 ${tz:-读不到} —— 按 4 改"; [ -z "$next" ] && next="4"; fi

  echo; echo "  第五步 · 自检与存档"
  wifi=$(networksetup -listallhardwareports 2>/dev/null | grep -A2 "Wi-Fi" | grep "Device" | awk '{print $2}')
  if [ -n "$wifi" ] && ifconfig "$wifi" 2>/dev/null | grep -q "status: active"; then ok "Wi-Fi 已连接"
  else warn "Wi-Fi 未连接（接口 ${wifi:-未识别}）"; fi
  if system_profiler SPBluetoothDataType 2>/dev/null | grep -q "Bluetooth Power: On"; then ok "蓝牙已开启"
  else warn "蓝牙开关没开"; fi
  if [ -f "$REPORT" ] || ls "$HOME/Desktop/macOS单系统诊断报告"* >/dev/null 2>&1; then ok "已有诊断报告"
  else warn "还没诊断报告 —— 建议按 7"; fi

  echo; echo "  结论"
  if [ -n "$next" ]; then echo "  ★ 现在请按 $next"
  else ok "必做项全部完成，这台机器可以正常用了"; info "想留档按 7"; fi
  echo "  标准顺序：3 写 EFI → 1 看现状 → 8 显卡驱动 → 9 声卡电源 → 4 时间 → 6 自检 → 7 存档"
  pause
}

# ───────────────────────────────────────────── 主循环
while true; do
  banner
  echo "  ━━ 第一步 · 先看清现状 ━━"
  echo "  1) 系统概览与显卡加速检查"
  echo "  2) 磁盘布局（判断是不是真的单系统）"
  echo
  echo "  ━━ 第二步 · 写引导 ━━"
  echo "  3) 把 OpenCore EFI 写进内置盘  ★ 单系统必做"
  echo
  echo "  ━━ 第三步 · 装驱动 ━━"
  echo "  8) 装 Intel Xe 显卡驱动（前提检查 + 一键安装）"
  echo "  9) 声卡与电源（layout 试错 + 修睡眠）"
  echo
  echo "  ━━ 第四步 · 系统设置 ━━"
  echo "  4) 时间与时区"
  echo
  echo "  ━━ 第五步 · 自检与存档 ━━"
  echo "  6) 硬件自检（Wi-Fi/蓝牙/音频/电池）"
  echo "  5) 第三方 kext 加载情况"
  echo "  7) 生成诊断报告到桌面"
  echo
  echo "  10) 我该按哪个？（按当前状态直接给下一步）"
  echo "  0) 退出"
  echo
  printf "请选择 [0-10]："
  read -r choice
  case "$choice" in
    1) show_overview ;;
    2) show_disk ;;
    3) install_efi ;;
    4) show_time ;;
    5) show_kext ;;
    6) show_hardware ;;
    7) make_report ;;
    8) xe_graphics ;;
    9) sound_power ;;
    10) checklist ;;
    0) echo "收工。"; exit 0 ;;
    *) echo "  只有 0-7。"; sleep 1 ;;
  esac
done