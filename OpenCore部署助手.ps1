# OpenCore EFI 部署助手 (dynabook G83 / Tiger Lake)
# 需在目标机上以管理员身份运行，目标文件保存为 UTF-8 with BOM
param([switch]$Elevated)

$ErrorActionPreference = 'Continue'

function Test-Admin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p  = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if (-not (Test-Admin)) {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass',
        '-File', ('"' + $PSCommandPath + '"'), '-Elevated'
    )
    exit
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

# ---------------------------------------------------------------- 版本信息
$script:AppName    = 'OpenCore EFI 部署助手'
$script:Version    = '1.2.0'
$script:BuildDate  = '2026-12-11'
$script:RepoUrl    = 'https://github.com/ershixiongdi-spec/G83-Hackintosh'

# ---------------------------------------------------------------- 路径与常量
$script:WorkDir    = Join-Path $env:USERPROFILE 'OpenCoreDeploy'
$script:EFIZip     = Join-Path $script:WorkDir 'EFI-1.5.3.zip'
$script:OCZip      = Join-Path $script:WorkDir 'OpenCore-1.0.8-RELEASE.zip'
$script:OutDir     = Join-Path $script:WorkDir 'EFIOut'
$script:OCDir      = Join-Path $script:WorkDir 'OCPkg'
$script:GuidFile   = Join-Path $script:WorkDir 'opencore_guid.txt'
$script:EspLetter  = $null
$script:Ctl        = @{}
$script:Steps      = @()

New-Item -ItemType Directory -Force -Path $script:WorkDir | Out-Null

$URL_EFI  = 'https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi/releases/latest/download/EFI-1.5.3.zip'
$URL_OC   = 'https://github.com/acidanthera/OpenCorePkg/releases/download/1.0.8/OpenCore-1.0.8-RELEASE.zip'
$URL_GFX  = 'https://github.com/b00t0x/WhateverXe-Graphics/releases/download/v0.4.6/WhateverXe-Graphics-0.4.6.pkg'
$URL_DMIC = 'https://github.com/xiananliu/TGLDmic-HAL-Fix/releases/download/hal-startup-fix-1/TGLDmic-HAL-startup-fix.pkg'

# ---------------------------------------------------------------- 工具函数
function Find-EfiRoot {
    if (-not (Test-Path -LiteralPath $script:OutDir)) { return $null }
    $d = Get-ChildItem -LiteralPath $script:OutDir -Directory -Recurse -ErrorAction SilentlyContinue |
         Where-Object { $_.Name -eq 'EFI' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'OC')) } |
         Select-Object -First 1
    if ($d) { return $d.FullName }
    return $null
}

function Find-Tool([string]$name) {
    if (-not (Test-Path -LiteralPath $script:OCDir)) { return $null }
    $p = Get-ChildItem -LiteralPath $script:OCDir -Recurse -Filter $name -ErrorAction SilentlyContinue |
         Select-Object -First 1
    if ($p) { return $p.FullName }
    return $null
}

function Get-Plists {
    $root = Find-EfiRoot
    if (-not $root) { return $null }
    $cfg = Join-Path $root 'OC\config.plist'
    if (Test-Path -LiteralPath $cfg) { return $cfg }
    return $null
}

function Get-PlistDict($doc, [string]$keyPath) {
    if (-not $doc) { return $null }
    $dict = $doc.SelectSingleNode('/plist/dict')
    if (-not $dict) { return $null }
    if ([string]::IsNullOrWhiteSpace($keyPath)) { return $dict }
    foreach ($seg in ($keyPath -split '/')) {
        if ([string]::IsNullOrWhiteSpace($seg)) { continue }
        $nodes = @($dict.ChildNodes | Where-Object { $_.NodeType -eq 'Element' })
        $next = $null
        for ($i = 0; $i -lt ($nodes.Count - 1); $i++) {
            if ($nodes[$i].Name -eq 'key' -and $nodes[$i].InnerText.Trim() -eq $seg) {
                if ($nodes[$i + 1].Name -eq 'dict') { $next = $nodes[$i + 1] }
                break
            }
        }
        if (-not $next) { return $null }
        $dict = $next
    }
    return $dict
}

# 三码位于 PlatformInfo > Generic 这一层，必须按嵌套路径查找，不能只看根 dict
function Get-PlistValue([string]$path, [string]$key, [string]$keyPath = 'PlatformInfo/Generic') {
    try {
        $doc = New-Object System.Xml.XmlDocument
        $doc.XmlResolver = $null
        $doc.Load($path)
        $dict = Get-PlistDict $doc $keyPath
        if (-not $dict) { return $null }
        $nodes = @($dict.ChildNodes | Where-Object { $_.NodeType -eq 'Element' })
        for ($i = 0; $i -lt ($nodes.Count - 1); $i++) {
            if ($nodes[$i].Name -eq 'key' -and $nodes[$i].InnerText.Trim() -eq $key) {
                $v = $nodes[$i + 1].InnerText
                if ($null -eq $v) { return $null }
                return $v.Trim()
            }
        }
    } catch { }
    return $null
}

function Set-PlistValue([string]$path, [string]$key, [string]$value, [string]$keyPath = 'PlatformInfo/Generic') {
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $doc.PreserveWhitespace = $true
    $doc.Load($path)
    $dict = Get-PlistDict $doc $keyPath
    if (-not $dict) { throw ('config.plist 结构异常：找不到 /plist/dict/' + ($keyPath -replace '/', '/dict/')) }
    $nodes = @($dict.ChildNodes | Where-Object { $_.NodeType -eq 'Element' })
    for ($i = 0; $i -lt ($nodes.Count - 1); $i++) {
        if ($nodes[$i].Name -eq 'key' -and $nodes[$i].InnerText.Trim() -eq $key) {
            $nodes[$i + 1].InnerText = $value
            $doc.Save($path)
            # XmlDocument 保存时会自动给 DOCTYPE 补一个空的内部子集 []，
            # ocvalidate / OpenCore 解析器遇到这个会报 Couldn't parse serialized file，必须还原
            $raw = [System.IO.File]::ReadAllText($path)
            if ($raw -match '<!DOCTYPE[^\r\n]*?\[\]>') {
                $raw = [regex]::Replace($raw, '<!DOCTYPE([^\r\n]*?)\[\]>', '<!DOCTYPE$1>')
                [System.IO.File]::WriteAllText($path, $raw, (New-Object System.Text.UTF8Encoding($false)))
            }
            return $true
        }
    }
    throw ("config.plist 里找不到键：" + $key + "（位置 " + $keyPath + "）")
}

function Get-FreeLetter {
    $used = @(Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    foreach ($l in @('S', 'T', 'U', 'V', 'W', 'X')) {
        if ($used -notcontains $l) { return $l }
    }
    return $null
}

function Mount-Esp {
    if ($script:EspLetter -and (Test-Path -LiteralPath ($script:EspLetter + ':\'))) {
        return $script:EspLetter
    }
    $letter = Get-FreeLetter
    if (-not $letter) { throw '没有空闲盘符可挂载 ESP' }
    & mountvol "${letter}:" /s 2>&1 | Out-Null
    if (Test-Path -LiteralPath ($letter + ':\EFI')) {
        $script:EspLetter = $letter
        return $letter
    }
    return $null
}

function Dismount-Esp {
    if ($script:EspLetter) {
        & mountvol ($script:EspLetter + ':') /d 2>&1 | Out-Null
        $script:EspLetter = $null
    }
}

function Get-NicRom {
    $nic = Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
           Where-Object { $_.Status -eq 'Up' -and $_.MacAddress } |
           Select-Object -First 1
    if (-not $nic) {
        $nic = Get-NetAdapter -Physical -ErrorAction SilentlyContinue |
               Where-Object { $_.MacAddress } | Select-Object -First 1
    }
    if (-not $nic) { throw '找不到可用网卡，无法生成 ROM 值' }
    $hex = ($nic.MacAddress -replace '[-:]', '')
    $bytes = for ($i = 0; $i -lt 12; $i += 2) { [Convert]::ToByte($hex.Substring($i, 2), 16) }
    return [Convert]::ToBase64String([byte[]]$bytes)
}

function Test-OcBootEntry {
    $raw = (& bcdedit /enum firmware 2>&1) -join "`n"
    return ($raw -match 'OpenCore\.efi')
}

function Get-OcGuid {
    if (Test-Path -LiteralPath $script:GuidFile) {
        $g = (Get-Content -LiteralPath $script:GuidFile -Raw).Trim()
        if ($g -match '^\{[0-9a-fA-F-]{36}\}$') { return $g }
    }
    $raw = (& bcdedit /enum firmware 2>&1) -join "`n"
    $idx = $raw.IndexOf('OpenCore.efi')
    if ($idx -lt 0) { return $null }
    $start = [Math]::Max(0, $idx - 600)
    $chunk = $raw.Substring($start, $idx - $start)
    $ms = [regex]::Matches($chunk, '\{[0-9a-fA-F-]{36}\}')
    if ($ms.Count -gt 0) { return $ms[$ms.Count - 1].Value }
    return $null
}

# ---------------------------------------------------------------- 窗体
$form = New-Object System.Windows.Forms.Form
$form.Text = $script:AppName + ' v' + $script:Version + ' — dynabook G83 / Tiger Lake'
$form.Size = New-Object System.Drawing.Size(940, 880)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$title = New-Object System.Windows.Forms.Label
$title.Text = $script:AppName
$title.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 16, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
$title.Location = New-Object System.Drawing.Point(18, 14)
$title.Size = New-Object System.Drawing.Size(500, 32)
$form.Controls.Add($title)

$verLabel = New-Object System.Windows.Forms.Label
$verLabel.Text = 'v' + $script:Version
$verLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$verLabel.ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$verLabel.Location = New-Object System.Drawing.Point(300, 22)
$verLabel.AutoSize = $true
$form.Controls.Add($verLabel)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = '按顺序完成 7 步即可完成 EFI 定制与部署。所有操作需管理员权限，本工具已自动提权。'
$sub.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$sub.Location = New-Object System.Drawing.Point(20, 48)
$sub.Size = New-Object System.Drawing.Size(880, 20)
$form.Controls.Add($sub)

$buildLabel = New-Object System.Windows.Forms.Label
$buildLabel.Text = $script:BuildDate + ' · ' + $script:RepoUrl
$buildLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$buildLabel.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$buildLabel.Location = New-Object System.Drawing.Point(630, 48)
$buildLabel.Size = New-Object System.Drawing.Size(275, 20)
$buildLabel.TextAlign = 'MiddleRight'
$form.Controls.Add($buildLabel)

$infoBox = New-Object System.Windows.Forms.GroupBox
$infoBox.Text = '本机环境'
$infoBox.Location = New-Object System.Drawing.Point(18, 74)
$infoBox.Size = New-Object System.Drawing.Size(886, 86)
$infoBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($infoBox)

$infoLabel = New-Object System.Windows.Forms.Label
$infoLabel.Location = New-Object System.Drawing.Point(12, 20)
$infoLabel.Size = New-Object System.Drawing.Size(860, 58)
$infoLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
$infoLabel.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$infoBox.Controls.Add($infoLabel)

$flow = New-Object System.Windows.Forms.FlowLayoutPanel
$flow.Location = New-Object System.Drawing.Point(18, 168)
$flow.Size = New-Object System.Drawing.Size(892, 400)
$flow.AutoScroll = $true
$flow.FlowDirection = 'TopDown'
$flow.WrapContents = $false
$flow.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$form.Controls.Add($flow)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(18, 620)
$logBox.Size = New-Object System.Drawing.Size(892, 120)
$logBox.Multiline = $true
$logBox.ScrollBars = 'Vertical'
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($logBox)

$linkBox = New-Object System.Windows.Forms.GroupBox
$linkBox.Text = '需要下载的资源（点击可直接打开）'
$linkBox.Location = New-Object System.Drawing.Point(18, 746)
$linkBox.Size = New-Object System.Drawing.Size(700, 84)
$linkBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($linkBox)

$linkY = 18
foreach ($pair in @(
        @{ T = 'EFI-1.5.3.zip（项目 EFI 包，约 51 MB）'; U = $URL_EFI },
        @{ T = 'OpenCore-1.0.8-RELEASE.zip（含 macserial / ocvalidate）'; U = $URL_OC },
        @{ T = 'WhateverXe-Graphics-0.4.6.pkg（装完系统后必装）'; U = $URL_GFX },
        @{ T = 'TGLDmic-HAL-startup-fix.pkg（装完系统后必装）'; U = $URL_DMIC })) {
    $ll = New-Object System.Windows.Forms.LinkLabel
    $ll.Text = $pair.T
    $ll.Tag = $pair.U
    $ll.Location = New-Object System.Drawing.Point(12, $linkY)
    $ll.Size = New-Object System.Drawing.Size(670, 16)
    $ll.LinkColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $ll.Add_LinkClicked({ param($s, $e) Start-Process $s.Tag })
    $linkBox.Controls.Add($ll)
    $linkY += 17
}

$runAll = New-Object System.Windows.Forms.Button
$runAll.Text = '一键全部执行'
$runAll.Location = New-Object System.Drawing.Point(730, 756)
$runAll.Size = New-Object System.Drawing.Size(174, 38)
$runAll.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$runAll.ForeColor = [System.Drawing.Color]::White
$runAll.FlatStyle = 'Flat'
$runAll.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($runAll)

$refresh = New-Object System.Windows.Forms.Button
$refresh.Text = '重新检测'
$refresh.Location = New-Object System.Drawing.Point(730, 794)
$refresh.Size = New-Object System.Drawing.Size(82, 32)
$refresh.FlatStyle = 'Flat'
$form.Controls.Add($refresh)

$prereqBtn = New-Object System.Windows.Forms.Button
$prereqBtn.Text = '安装必读'
$prereqBtn.Location = New-Object System.Drawing.Point(822, 794)
$prereqBtn.Size = New-Object System.Drawing.Size(82, 32)
$prereqBtn.FlatStyle = 'Flat'
$prereqBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$prereqBtn.ForeColor = [System.Drawing.Color]::FromArgb(180, 83, 9)
$form.Controls.Add($prereqBtn)

# ---------------------------------------------------------------- 安装必读
$script:PrereqText = @'
七步绿色只说明「引导」搭好了：EFI 进了 ESP、OpenCore 启动项建好、顺序设对。
真正点开机装 macOS 之前，还差两样东西。

━━━ 第一步：给 macOS 腾空间 ━━━

· 建议把 C 盘从 237 GB 压到 115 GB 左右，空出约 120 GB 未分配空间
· 压缩完不要新建分区，让磁盘工具在安装时自己格式化
· 操作路径：Win+X → 磁盘管理 → 右键 C 盘 → 压缩卷 → 输入 122880（单位 MB）
· 如果压缩上限不到 120 GB，先关闭休眠（管理员 CMD 执行 powercfg /h off）再试

━━━ 第二步：准备恢复镜像 ━━━

· 需要一个约 884 MB 的 BaseSystem.dmg + BaseSystem.chunklist
· 放在 com.apple.recovery.boot 文件夹里（文件夹名一个字都不能改）
· 本机 ESP 只有 256 MB，装不下，所以只能另找地方放

方案 A｜U 盘（推荐）
· 8 GB 以上 U 盘，格式化为 FAT32
· 根目录建 com.apple.recovery.boot，把两个文件放进去
· 插着开机，OpenCore 选单里就会出现「macOS Base System」
· 做完 U 盘还能留着备用，不动机器上任何分区

方案 B｜内置小分区
· 在压缩出来的空间尾部划一个 1.2 GB 的 FAT32 分区，卷标 OCRECOVERY
· 跟之前那台 G83 的做法一样，把 com.apple.recovery.boot 放进去
· 不占 U 盘，但要在 Windows 里多一次分区操作

━━━ 然后才开始装 ━━━

重启 → 开机按 F12 → 选 OpenCore → 选「macOS Base System」
→ 进入恢复环境 → 磁盘工具 → 把 120 GB 未分配空间抹成 APFS → 开始安装

━━━ 两条必须记住的 ━━━

① 安装器里只能选「未分配的空间」
   它和 Windows 的 C 盘（显示为主分区 1xx GB）只差不到 1 GB，看错就全没了。
   如果弹出「需要格式化此分区」，立刻取消，说明选错了。

② 装完 macOS 后，Windows 会把自己排回第一启动项
   需要重新跑本工具的第 ⑦ 步，把 OpenCore 调回第一顺位，否则开机会直接进 Windows。

━━━ 装完进系统后必装两个包 ━━━

· WhateverXe-Graphics-0.4.6.pkg（核显加速，不装会白屏 + 鼠标卡顿）
· TGLDmic-HAL-startup-fix.pkg（内置麦克风）
安装顺序无所谓，装完重启。成功后「关于本机」应显示 Intel Iris Xe Graphics、VRAM 1536 MB。
'@

function Show-PrereqDialog {
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '安装必读 — 七步之后还差什么（v' + $script:Version + '）'
    $dlg.Size = New-Object System.Drawing.Size(760, 700)
    $dlg.StartPosition = 'CenterParent'
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
    $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $dlg.MinimizeBox = $false
    $dlg.MaximizeBox = $false

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(14, 14)
    $tb.Size = New-Object System.Drawing.Size(716, 590)
    $tb.Multiline = $true
    $tb.ReadOnly = $true
    $tb.ScrollBars = 'Vertical'
    $tb.WordWrap = $true
    $tb.BackColor = [System.Drawing.Color]::White
    $tb.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
    $tb.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $tb.Text = $script:PrereqText.Replace("`r`n", "`n")
    $dlg.Controls.Add($tb)

    $copyBtn = New-Object System.Windows.Forms.Button
    $copyBtn.Text = '复制全文'
    $copyBtn.Location = New-Object System.Drawing.Point(560, 618)
    $copyBtn.Size = New-Object System.Drawing.Size(80, 32)
    $copyBtn.FlatStyle = 'Flat'
    $copyBtn.Add_Click({ Set-Clipboard -Value $script:PrereqText; $copyBtn.Text = '已复制' })
    $dlg.Controls.Add($copyBtn)

    $closeBtn = New-Object System.Windows.Forms.Button
    $closeBtn.Text = '知道了'
    $closeBtn.Location = New-Object System.Drawing.Point(650, 618)
    $closeBtn.Size = New-Object System.Drawing.Size(80, 32)
    $closeBtn.FlatStyle = 'Flat'
    $closeBtn.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $closeBtn.ForeColor = [System.Drawing.Color]::White
    $closeBtn.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($closeBtn)
    $dlg.AcceptButton = $closeBtn

    [void]$dlg.ShowDialog($form)
}

$prereqBtn.Add_Click({ Show-PrereqDialog })

# ---------------------------------------------------------------- 日志
function Write-Log([string]$msg) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $msg
    $logBox.AppendText($line + "`r`n")
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

# ---------------------------------------------------------------- 环境信息
function Update-Info {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append('管理员权限：' + $(if (Test-Admin) { '已获取' } else { '未获取（请以管理员身份运行）' }) + '    ')
    $os = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue)
    if ($os) { [void]$sb.Append('系统：' + $os.Caption + ' Build ' + $os.BuildNumber + '    ') }
    $sboot = Get-Disk -Number 0 -ErrorAction SilentlyContinue
    if ($sboot) { [void]$sb.Append('系统盘：' + $sboot.PartitionStyle + '    ') }
    try {
        $sbv = Confirm-SecureBootUEFI -ErrorAction Stop
        [void]$sb.Append('Secure Boot：' + $(if ($sbv) { '已启用（装黑苹果需关闭）' } else { '已关闭（正确）' }))
    } catch { [void]$sb.Append('Secure Boot：无法读取（非 UEFI 启动或权限不足）') }
    [void]$sb.Append("`r`n")
    try {
        $bl = Get-BitLockerVolume -MountPoint 'C:' -ErrorAction Stop
        [void]$sb.Append('BitLocker：' + $bl.ProtectionStatus + ' / ' + $bl.VolumeStatus +
            $(if ($bl.ProtectionStatus -ne 'Off') { '（装 macOS 前必须解密）' } else { '（正确）' }))
    } catch { [void]$sb.Append('BitLocker：未启用或无法读取') }
    [void]$sb.Append('    工作目录：' + $script:WorkDir + '    版本：v' + $script:Version)
    $infoLabel.Text = $sb.ToString()
}

# ---------------------------------------------------------------- 步骤检测
function Check-Step([string]$id) {
    switch ($id) {
        'EFI' {
            if (-not (Test-Path -LiteralPath $script:EFIZip)) {
                return @{ Done = $false; Msg = '未下载 EFI-1.5.3.zip，点右侧按钮自动下载' }
            }
            $len = (Get-Item -LiteralPath $script:EFIZip).Length
            if ($len -lt 40MB) { return @{ Done = $false; Msg = 'EFI 包不完整（当前 ' + [math]::Round($len/1MB,1) + ' MB，应约 51 MB），请重新下载' } }
            if (-not (Find-EfiRoot)) { return @{ Done = $false; Msg = '已下载压缩包但尚未解压，点按钮完成解压' } }
            return @{ Done = $true; Msg = '已下载并解压完成' }
        }
        'OC' {
            $ms = Find-Tool 'macserial.exe'
            $ov = Find-Tool 'ocvalidate.exe'
            if (-not $ms -or -not $ov) {
                return @{ Done = $false; Msg = '缺少工具：' + $(if (-not $ms) { 'macserial.exe ' } else { '' }) + $(if (-not $ov) { 'ocvalidate.exe' } else { '' }) }
            }
            return @{ Done = $true; Msg = 'macserial 与 ocvalidate 就绪' }
        }
        'SMBIOS' {
            $cfg = Get-Plists
            if (-not $cfg) { return @{ Done = $false; Msg = '未找到 config.plist，请先完成第 ① 步' } }
            $sn  = Get-PlistValue $cfg 'SystemSerialNumber'
            $mlb = Get-PlistValue $cfg 'MLB'
            $uuid = Get-PlistValue $cfg 'SystemUUID'
            $rom = Get-PlistValue $cfg 'ROM'
            $bad = @()
            if ([string]::IsNullOrWhiteSpace($sn) -or $sn.Length -ne 12) { $bad += '序列号' }
            if ([string]::IsNullOrWhiteSpace($mlb) -or $mlb.Length -lt 13) { $bad += 'MLB' }
            if ([string]::IsNullOrWhiteSpace($uuid)) { $bad += 'UUID' }
            if ([string]::IsNullOrWhiteSpace($rom)) { $bad += 'ROM' }
            if ($bad.Count -gt 0) {
                return @{ Done = $false; Msg = '以下字段未填写或格式不对：' + ($bad -join '、') + '（原版 EFI 这四项为空，必须自己生成）' }
            }
            if ($sn -eq 'C00000000000') { return @{ Done = $false; Msg = '序列号是占位值，需要重新生成' } }
            return @{ Done = $true; Msg = 'SN=' + $sn + '  MLB=' + $mlb }
        }
        'VALIDATE' {
            $cfg = Get-Plists
            if (-not $cfg) { return @{ Done = $false; Msg = '未找到 config.plist' } }
            $ov = Find-Tool 'ocvalidate.exe'
            if (-not $ov) { return @{ Done = $false; Msg = '缺少 ocvalidate.exe，请先完成第 ② 步' } }
            $out = (& $ov $cfg 2>&1) -join "`n"
            if ($out -match 'No issues found') { return @{ Done = $true; Msg = 'ocvalidate 校验通过（No issues found）' } }
            $first = ($out -split "`n" | Where-Object { $_.Trim() -ne '' } | Select-Object -First 2) -join ' / '
            return @{ Done = $false; Msg = '校验未通过：' + $first }
        }
        'DEPLOY' {
            $root = Find-EfiRoot
            if (-not $root) { return @{ Done = $false; Msg = '本地还没有可部署的 EFI 目录' } }
            try { $l = Mount-Esp } catch { return @{ Done = $false; Msg = '挂载 ESP 失败：' + $_.Exception.Message } }
            if (-not $l) { return @{ Done = $false; Msg = '未能挂载 ESP 分区（可能不是 UEFI 启动或 ESP 已满）' } }
            $ok = Test-Path -LiteralPath ($l + ':\EFI\OC\OpenCore.efi')
            $msg = if ($ok) { 'ESP 中已存在 \EFI\OC\OpenCore.efi' } else { 'ESP 中还没有 OpenCore，点按钮部署' }
            Dismount-Esp
            return @{ Done = $ok; Msg = $msg }
        }
        'BOOTENTRY' {
            if (Test-OcBootEntry) {
                $g = Get-OcGuid
                return @{ Done = $true; Msg = 'UEFI 启动项已存在 ' + $(if ($g) { $g } else { '' }) }
            }
            return @{ Done = $false; Msg = '固件里还没有 OpenCore 启动项' }
        }
        'ORDER' {
            $g = Get-OcGuid
            if (-not $g) { return @{ Done = $false; Msg = '还没有 OpenCore 启动项，请先完成第 ⑥ 步' } }
            $raw = (& bcdedit /enum firmware 2>&1) -join "`n"
            $i = $raw.IndexOf('{fwbootmgr}')
            if ($i -lt 0) { return @{ Done = $false; Msg = '读取不到 UEFI 启动顺序' } }
            $seg = $raw.Substring($i, [Math]::Min(700, $raw.Length - $i))
            $pOc = $seg.IndexOf($g, [StringComparison]::OrdinalIgnoreCase)
            $pWin = $seg.IndexOf('{bootmgr}')
            if ($pOc -ge 0 -and ($pWin -lt 0 -or $pOc -lt $pWin)) {
                return @{ Done = $true; Msg = 'OpenCore 已是第一启动项' }
            }
            return @{ Done = $false; Msg = 'OpenCore 不在第一位，开机可能直接进 Windows' }
        }
    }
    return @{ Done = $false; Msg = '未知步骤' }
}

# ---------------------------------------------------------------- 步骤执行
function Invoke-Step([string]$id) {
    switch ($id) {
        'EFI' {
            if (-not (Test-Path -LiteralPath $script:EFIZip) -or (Get-Item -LiteralPath $script:EFIZip).Length -lt 40MB) {
                Write-Log '开始下载 EFI-1.5.3.zip（约 51 MB）...'
                & curl.exe -L --retry 3 -o $script:EFIZip $URL_EFI 2>&1 | Out-Null
                if (-not (Test-Path -LiteralPath $script:EFIZip)) { throw '下载失败，请检查网络或手动打开下载链接' }
                Write-Log ('下载完成：' + [math]::Round((Get-Item -LiteralPath $script:EFIZip).Length / 1MB, 1) + ' MB')
            }
            if (-not (Find-EfiRoot)) {
                Write-Log '解压 EFI 包...'
                if (Test-Path -LiteralPath $script:OutDir) { Remove-Item -LiteralPath $script:OutDir -Recurse -Force }
                Expand-Archive -LiteralPath $script:EFIZip -DestinationPath $script:OutDir -Force
                Write-Log '解压完成'
            }
        }
        'OC' {
            if (-not (Find-Tool 'ocvalidate.exe') -or -not (Find-Tool 'macserial.exe')) {
                Write-Log '下载 OpenCorePkg 1.0.8 RELEASE（约 60 MB）...'
                & curl.exe -L --retry 3 -o $script:OCZip $URL_OC 2>&1 | Out-Null
                if (-not (Test-Path -LiteralPath $script:OCZip)) { throw 'OpenCorePkg 下载失败' }
                Write-Log '解压 OpenCorePkg...'
                if (Test-Path -LiteralPath $script:OCDir) { Remove-Item -LiteralPath $script:OCDir -Recurse -Force }
                Expand-Archive -LiteralPath $script:OCZip -DestinationPath $script:OCDir -Force
                Write-Log '工具就绪'
            }
        }
        'SMBIOS' {
            $cfg = Get-Plists
            if (-not $cfg) { throw '未找到 config.plist，请先执行第 ① 步' }
            $ms = Find-Tool 'macserial.exe'
            if (-not $ms) { throw '缺少 macserial.exe，请先执行第 ② 步' }
            Write-Log '生成 MacBookPro16,2 三码...'
            $out = (& $ms -m 'MacBookPro16,2' -n 1 2>&1) -join "`n"
            $m = [regex]::Match($out, '([A-Z0-9]{10,12})\s*\|\s*([A-Z0-9]{14,20})')
            if (-not $m.Success) { throw '没能从 macserial 输出里解析出序列号，输出：' + $out }
            $sn  = $m.Groups[1].Value
            $mlb = $m.Groups[2].Value
            $uuid = [guid]::NewGuid().ToString().ToUpper()
            $rom  = Get-NicRom
            $null = Set-PlistValue $cfg 'SystemSerialNumber' $sn
            $null = Set-PlistValue $cfg 'MLB' $mlb
            $null = Set-PlistValue $cfg 'SystemUUID' $uuid
            $null = Set-PlistValue $cfg 'ROM' $rom
            Write-Log ('已写入：SN=' + $sn + '  MLB=' + $mlb)
            Write-Log ('UUID=' + $uuid + '  ROM=' + $rom)
        }
        'VALIDATE' {
            $cfg = Get-Plists
            if (-not $cfg) { throw '未找到 config.plist' }
            $ov = Find-Tool 'ocvalidate.exe'
            if (-not $ov) { throw '缺少 ocvalidate.exe，请先执行第 ② 步' }
            Write-Log '运行 ocvalidate 校验...'
            $out = (& $ov $cfg 2>&1) -join "`n"
            Write-Log ($out.Trim())
            if ($out -notmatch 'No issues found') { throw '校验未通过，详见日志' }
        }
        'DEPLOY' {
            $root = Find-EfiRoot
            if (-not $root) { throw '没有可部署的 EFI 目录' }
            $l = Mount-Esp
            if (-not $l) { throw '挂载 ESP 失败' }
            Write-Log ('ESP 已挂载到 ' + $l + ':')
            $dst = Join-Path ($l + ':\') 'EFI'
            if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst | Out-Null }
            Get-ChildItem -LiteralPath $root -Force | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
            }
            if (-not (Test-Path -LiteralPath (Join-Path $dst 'OC\OpenCore.efi'))) {
                throw '复制后仍未找到 \EFI\OC\OpenCore.efi'
            }
            Write-Log 'EFI 已写入 ESP，OpenCore.efi 存在'
            Dismount-Esp
        }
        'BOOTENTRY' {
            if (Test-OcBootEntry) { Write-Log '启动项已存在，跳过'; return }
            Write-Log '创建 OpenCore 启动项...'
            $out = (& bcdedit /copy '{bootmgr}' /d 'OpenCore' 2>&1) -join "`n"
            $m = [regex]::Match($out, '\{[0-9a-fA-F-]{36}\}')
            if (-not $m.Success) { throw '创建启动项失败：' + $out }
            $g = $m.Value
            Write-Log ('新启动项 GUID：' + $g)
            & bcdedit /set $g path '\EFI\OC\OpenCore.efi' 2>&1 | Out-Null
            & bcdedit /set $g description 'OpenCore' 2>&1 | Out-Null
            Set-Content -LiteralPath $script:GuidFile -Value $g -Encoding ascii
            Write-Log '启动项创建完成'
        }
        'ORDER' {
            $g = Get-OcGuid
            if (-not $g) { throw '找不到 OpenCore 启动项，请先执行第 ⑥ 步' }
            Write-Log ('把 OpenCore 设为第一启动项：' + $g)
            & bcdedit /set '{fwbootmgr}' displayorder $g /addfirst 2>&1 | Out-Null
            Write-Log '启动顺序已更新'
        }
        default { throw '未知步骤' }
    }
}

# ---------------------------------------------------------------- 构建步骤卡片
$stepDefs = @(
    @{ Id = 'EFI';       Title = '① 下载并解压 EFI 包';       Hint = '自动下载 EFI-1.5.3.zip 并解压，得到 EFI/OC/config.plist' },
    @{ Id = 'OC';        Title = '② 准备 OpenCore 工具';      Hint = '下载 OpenCorePkg 1.0.8，取出 macserial 与 ocvalidate' },
    @{ Id = 'SMBIOS';    Title = '③ 生成三码并写入 config';    Hint = '生成 MacBookPro16,2 序列号、MLB、UUID，ROM 取自本机网卡' },
    @{ Id = 'VALIDATE';  Title = '④ 校验 config.plist';       Hint = '用 ocvalidate 检查配置，必须是 No issues found' },
    @{ Id = 'DEPLOY';    Title = '⑤ 部署 EFI 到 ESP 分区';    Hint = '挂载 ESP 并把 EFI 目录写入（会自动合并，不动 Microsoft）' },
    @{ Id = 'BOOTENTRY'; Title = '⑥ 创建 OpenCore 启动项';    Hint = '复制 bootmgr 条目并指向 \\EFI\\OC\\OpenCore.efi' },
    @{ Id = 'ORDER';     Title = '⑦ 设为第一启动项';          Hint = '把 OpenCore 提到启动顺序最前，开机先进它的选单' }
)

foreach ($d in $stepDefs) {
    $card = New-Object System.Windows.Forms.Panel
    $card.Width = 872
    $card.Height = 66
    $card.BackColor = [System.Drawing.Color]::White
    $card.BorderStyle = 'FixedSingle'
    $card.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 6)

    $lblT = New-Object System.Windows.Forms.Label
    $lblT.Text = $d.Title
    $lblT.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
    $lblT.Location = New-Object System.Drawing.Point(10, 8)
    $lblT.Size = New-Object System.Drawing.Size(240, 22)
    $lblT.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
    $card.Controls.Add($lblT)

    $lblH = New-Object System.Windows.Forms.Label
    $lblH.Text = $d.Hint
    $lblH.Location = New-Object System.Drawing.Point(10, 31)
    $lblH.Size = New-Object System.Drawing.Size(240, 30)
    $lblH.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
    $card.Controls.Add($lblH)

    $lblS = New-Object System.Windows.Forms.Label
    $lblS.Text = '检测中...'
    $lblS.Location = New-Object System.Drawing.Point(258, 8)
    $lblS.Size = New-Object System.Drawing.Size(490, 18)
    $lblS.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
    $card.Controls.Add($lblS)

    $lblD = New-Object System.Windows.Forms.Label
    $lblD.Text = ''
    $lblD.Location = New-Object System.Drawing.Point(258, 28)
    $lblD.Size = New-Object System.Drawing.Size(490, 32)
    $lblD.ForeColor = [System.Drawing.Color]::FromArgb(71, 85, 105)
    $card.Controls.Add($lblD)

    $btn = New-Object System.Windows.Forms.Button
    $btn.Text = '执行'
    $btn.Location = New-Object System.Drawing.Point(760, 16)
    $btn.Size = New-Object System.Drawing.Size(96, 32)
    $btn.FlatStyle = 'Flat'
    $btn.BackColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
    $btn.Tag = $d.Id
    $btn.Add_Click({ param($s, $e) Invoke-StepSafe $s.Tag })
    $card.Controls.Add($btn)

    $flow.Controls.Add($card)
    $script:Ctl[$d.Id] = @{ Status = $lblS; Detail = $lblD; Button = $btn; Title = $d.Title }
}

function Invoke-StepSafe([string]$id) {
    try {
        Invoke-Step $id
    } catch {
        Write-Log ('【失败】' + $_.Exception.Message)
    }
    [System.Windows.Forms.Application]::DoEvents()
    Update-All
}

function Update-All {
    $script:EspLetter = $script:EspLetter
    foreach ($k in $script:Ctl.Keys) {
        $r = Check-Step $k
        $c = $script:Ctl[$k]
        if ($r.Done) {
            $c.Status.Text = '✔ 已完成'
            $c.Status.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
            $c.Detail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
            $c.Button.Text = '重做'
        } else {
            $c.Status.Text = '✘ 未完成'
            $c.Status.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
            $c.Detail.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
            $c.Button.Text = '执行'
        }
        $c.Detail.Text = $r.Msg
    }
    Update-Info
    $allDone = $true
    foreach ($k in $script:Ctl.Keys) { if (-not $script:Ctl[$k].Status.Text.StartsWith('✔')) { $allDone = $false } }
    if ($allDone -and -not $script:HintedDone) {
        $script:HintedDone = $true
        Write-Log '七步已全部完成 —— 但这只是「引导」部分。'
        Write-Log '开始安装前还需：① 压缩 C 盘腾出约 120 GB 未分配  ② 准备 BaseSystem.dmg 恢复镜像'
        Write-Log '详细步骤见右下角「安装必读」按钮。'
    }
}

$runAll.Add_Click({
    foreach ($id in @('EFI', 'OC', 'SMBIOS', 'VALIDATE', 'DEPLOY', 'BOOTENTRY', 'ORDER')) {
        Write-Log ('===== 执行 ' + $script:Ctl[$id].Title + ' =====')
        Invoke-StepSafe $id
    }
    Write-Log '===== 全部步骤执行完毕 ====='
})

$refresh.Add_Click({ Update-All; Write-Log '已重新检测' })

$form.Add_Shown({
    Write-Log ($script:AppName + ' v' + $script:Version + '（构建 ' + $script:BuildDate + '）已启动')
    Write-Log '工作目录：' + $script:WorkDir
    Write-Log '提示：第 ⑤ 步会写入 ESP 分区，第 ⑥⑦ 步会修改 UEFI 启动项'
    Update-All
})

[void]$form.ShowDialog()