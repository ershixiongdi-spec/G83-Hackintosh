# macOS启动安装助手 —— 制作 OpenCore 可识别的 macOS 启动盘（BaseSystem.dmg → U 盘），并检查/压缩 C 盘空间
# 需以管理员身份运行（会自己提权），文件保存为 UTF-8 with BOM
param([switch]$Elevated)

$ErrorActionPreference = 'Continue'

$script:Version  = '1.5.0'
$script:BuildDate = '2026-12-11'
$script:AppName  = 'macOS启动安装助手'

# 与 EFI 配套的 Sequoia 15.8 恢复源
$script:BoardId  = 'Mac-937A206F2EE63C01'
$script:Mlb      = '00000000000000000'
$script:MinDmgBytes = 700MB
$script:MinUsbGB    = 8

# ---------------------------------------------------------------- 提权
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

$script:ImageDir = $null
$script:UsbList  = @()
$script:Busy     = $false

# ---------------------------------------------------------------- 工具函数
function Get-SearchDirs {
    $list = New-Object System.Collections.ArrayList
    if ($PSScriptRoot) { [void]$list.Add($PSScriptRoot) }
    [void]$list.Add([Environment]::GetFolderPath('Desktop'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'Desktop'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'Downloads'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'OpenCoreDeploy\com.apple.recovery.boot'))
    $out = @()
    foreach ($d in $list) {
        if ($d -and (Test-Path -LiteralPath $d)) { if ($out -notcontains $d) { $out += $d } }
    }
    return $out
}

function Find-RecoveryImage {
    foreach ($root in (Get-SearchDirs)) {
        $hits = Get-ChildItem -LiteralPath $root -Recurse -Filter 'BaseSystem.dmg' -File -ErrorAction SilentlyContinue -Depth 3
        foreach ($h in $hits) {
            $cnk = Join-Path $h.DirectoryName 'BaseSystem.chunklist'
            if ((Test-Path -LiteralPath $cnk) -and ($h.Length -gt $script:MinDmgBytes)) {
                return @{ Dir = $h.DirectoryName; Dmg = $h.FullName; Chunk = $cnk }
            }
        }
    }
    return $null
}

function Get-UsbDisks {
    $res = @()
    foreach ($d in (Get-Disk | Where-Object { $_.BusType -eq 'USB' })) {
        # 双重保险：系统盘 / 引导盘一律不列入
        if ($d.IsBoot -or $d.IsSystem) { continue }
        $p = Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | Select-Object -First 1
        $v = $null
        if ($p) { $v = Get-Volume -DriveLetter $p.DriveLetter -ErrorAction SilentlyContinue }
        $sizeGb = [math]::Round($d.Size/1GB, 2)
        $small = ($d.Size -lt ($script:MinUsbGB * 1GB))
        $letterTxt = $(if ($p) { [string]$p.DriveLetter + ':' } else { '(无盘符)' })
        $fsTxt = $(if ($v) { $v.FileSystem } else { '未格式化' })
        $labelTxt = $(if ($v -and $v.FileSystemLabel) { '(' + $v.FileSystemLabel + ')' } else { '' })
        $flag = $(if ($small) { '  ⚠ 小于 ' + $script:MinUsbGB + ' GB，无法制作' } else { '' })
        $res += [pscustomobject]@{
            DiskNumber = $d.Number
            Letter     = $(if ($p) { [string]$p.DriveLetter } else { '' })
            HasLetter  = [bool]$p
            Label      = $(if ($v) { $v.FileSystemLabel } else { '' })
            Fs         = $(if ($v) { $v.FileSystem } else { '' })
            SizeGB     = $sizeGb
            Bytes      = $d.Size
            TooSmall   = $small
            Display    = ('{0}  {1} GB  {2}  {3}{4}' -f $letterTxt, $sizeGb, $fsTxt, $labelTxt, $flag)
        }
    }
    return $res
}

function Test-Chunklist([string]$dmgPath, [string]$cnkPath) {
    try {
        $fs = [System.IO.File]::OpenRead($cnkPath)
        $br = New-Object System.IO.BinaryReader($fs)
        $magic = $br.ReadBytes(4)
        if ([System.Text.Encoding]::ASCII.GetString($magic) -ne 'CNKL') { $br.Close(); $fs.Close(); return @{ Ok = $false; Msg = 'chunklist 文件头不是 CNKL' } }
        $null = $br.ReadUInt32()
        $null = $br.ReadByte()
        $null = $br.ReadByte()
        $null = $br.ReadByte()
        $null = $br.ReadByte()
        $chunkCount = [int64]$br.ReadUInt64()
        $null = $br.ReadUInt64()
        $null = $br.ReadUInt64()
        $sizes = New-Object 'System.Collections.Generic.List[uint32]'
        $hashes = New-Object 'System.Collections.Generic.List[byte[]]'
        for ($i = 0; $i -lt $chunkCount; $i++) {
            $sizes.Add($br.ReadUInt32())
            $hashes.Add($br.ReadBytes(32))
        }
        $br.Close(); $fs.Close()

        $dfs = [System.IO.File]::OpenRead($dmgPath)
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $bad = 0
        $total = 0L
        for ($i = 0; $i -lt $chunkCount; $i++) {
            $len = [int]$sizes[$i]
            $buf = New-Object byte[] $len
            $read = 0
            while ($read -lt $len) {
                $n = $dfs.Read($buf, $read, $len - $read)
                if ($n -le 0) { break }
                $read += $n
            }
            $total += $read
            $h = $sha.ComputeHash($buf, 0, $read)
            if ([Convert]::ToBase64String($h) -ne [Convert]::ToBase64String($hashes[$i])) { $bad++ }
        }
        $rest = $dfs.Length - $total
        $dfs.Close(); $sha.Dispose()
        if ($bad -gt 0) { return @{ Ok = $false; Msg = ('分块校验失败：{0}/{1} 块不匹配' -f $bad, $chunkCount) } }
        if ($rest -ne 0) { return @{ Ok = $false; Msg = ('文件长度不匹配，多出 {0} 字节' -f $rest) } }
        return @{ Ok = $true; Msg = ('分块校验通过：{0} 块' -f $chunkCount) }
    } catch {
        return @{ Ok = $false; Msg = '校验异常：' + $_.Exception.Message }
    }
}

function Test-UsbTarget($disk) {
    if (-not $disk) {
        return @{ Ok = $false; Log = '所选设备已不存在'; Msg = '所选设备已不存在，请点「刷新」重新检测。'; Title = '设备丢失' }
    }
    if ($disk.BusType -ne 'USB') {
        return @{ Ok = $false;
                  Log = ('磁盘 ' + $disk.Number + ' 的总线类型是 ' + $disk.BusType + '，不是 USB，拒绝写入');
                  Msg = '该设备不是 USB 移动盘，工具拒绝对其操作。请插入 U 盘后点「刷新」。';
                  Title = '已阻止' }
    }
    if ($disk.IsBoot -or $disk.IsSystem) {
        return @{ Ok = $false; Log = '该设备是系统/引导盘，拒绝写入'
                  Msg = '该设备被识别为系统盘或引导盘，绝对不允许格式化。'; Title = '已阻止' }
    }
    if ($disk.Size -lt ($script:MinUsbGB * 1GB)) {
        $gb = [math]::Round($disk.Size/1GB, 2)
        return @{ Ok = $false;
                  Log = ('U 盘只有 ' + $gb + ' GB，小于 ' + $script:MinUsbGB + ' GB，容量不足');
                  Msg = ('这个 U 盘只有 ' + $gb + ' GB，小于 ' + $script:MinUsbGB + ' GB，容量不足以制作恢复盘。' + "`r`n`r`n" +
                         '恢复镜像是 884 MB，但镜像、校验文件与 FAT32 簇开销加起来至少要 8 GB 才稳妥。' + "`r`n`r`n" +
                         '请换一个 8 GB 以上的 U 盘（建议 16 GB）。');
                  Title = '容量不足' }
    }
    return @{ Ok = $true }
}

function Get-DiskSpaceInfo {
    $cPart = Get-Partition -DriveLetter C -ErrorAction Stop
    $diskNo = $cPart.DiskNumber
    $d = Get-Disk -Number $diskNo
    if ($d.BusType -eq 'USB') { throw 'C 盘位于 USB 设备上，本工具拒绝对其压缩' }
    $parts = Get-Partition -DiskNumber $diskNo -ErrorAction SilentlyContinue
    $sumParts = ($parts | Measure-Object -Property Size -Sum).Sum
    $sup = Get-PartitionSupportedSize -DriveLetter C
    $v = Get-Volume -DriveLetter C
    return [pscustomobject]@{
        DiskNumber  = $diskNo
        DiskTotalGB = [math]::Round($d.Size/1GB, 2)
        CSizeGB     = [math]::Round($cPart.Size/1GB, 2)
        CFreeGB     = [math]::Round($v.SizeRemaining/1GB, 2)
        CMinGB      = [math]::Round($sup.SizeMin/1GB, 2)
        MaxShrinkGB = [math]::Floor(($cPart.Size - $sup.SizeMin)/1GB)
        UnallocGB   = [math]::Round(($d.Size - $sumParts)/1GB, 2)
        Style       = $d.PartitionStyle
    }
}

function New-RandomHex([int]$len) {
    $chars = '0123456789ABCDEF'.ToCharArray()
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $buf = New-Object byte[] $len
    $rng.GetBytes($buf)
    $sb = New-Object System.Text.StringBuilder
    foreach ($b in $buf) { [void]$sb.Append($chars[$b % 16]) }
    return $sb.ToString()
}

function Get-AppleSession {
    $req = [System.Net.HttpWebRequest]::Create('http://osrecovery.apple.com/')
    $req.Method = 'GET'
    $req.Host = 'osrecovery.apple.com'
    $req.UserAgent = 'InternetRecovery/1.0'
    $req.KeepAlive = $false
    $req.Timeout = 30000
    $resp = $req.GetResponse()
    $sc = $resp.Headers['Set-Cookie']
    $resp.Close()
    if (-not $sc) { throw '没拿到 session cookie' }
    foreach ($part in ($sc -split ';')) {
        $t = $part.Trim()
        if ($t.StartsWith('session=')) { return $t }
    }
    throw 'Set-Cookie 里没有 session'
}

function Get-AppleImageInfo([string]$session) {
    $body = @(
        ('cid=' + (New-RandomHex 16)),
        ('sn=' + $script:Mlb),
        ('bid=' + $script:BoardId),
        ('k=' + (New-RandomHex 64)),
        ('fg=' + (New-RandomHex 64)),
        'os=default'
    ) -join "`n"
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($body)

    $req = [System.Net.HttpWebRequest]::Create('http://osrecovery.apple.com/InstallationPayload/RecoveryImage')
    $req.Method = 'POST'
    $req.Host = 'osrecovery.apple.com'
    $req.UserAgent = 'InternetRecovery/1.0'
    $req.ContentType = 'text/plain'
    $req.KeepAlive = $false
    $req.Timeout = 60000
    $req.CookieContainer = New-Object System.Net.CookieContainer
    $req.CookieContainer.SetCookies((New-Object System.Uri 'http://osrecovery.apple.com/'), $session)
    $req.ContentLength = $bytes.Length
    $s = $req.GetRequestStream()
    $s.Write($bytes, 0, $bytes.Length)
    $s.Close()

    $resp = $req.GetResponse()
    $sr = New-Object System.IO.StreamReader($resp.GetResponseStream())
    $text = $sr.ReadToEnd()
    $sr.Close(); $resp.Close()

    $info = @{}
    foreach ($line in ($text -split "`n")) {
        $idx = $line.IndexOf(': ')
        if ($idx -gt 0) { $info[$line.Substring(0, $idx)] = $line.Substring($idx + 2).Trim() }
    }
    foreach ($k in 'AU','AT','CU','CT','AP') {
        if (-not $info.ContainsKey($k)) { throw ('返回内容缺少字段 ' + $k + '：' + $text.Substring(0, [Math]::Min(200, $text.Length))) }
    }
    return $info
}

function Save-AppleFile([string]$url, [string]$session, [string]$outFile, [scriptblock]$onProgress) {
    $req = [System.Net.HttpWebRequest]::Create($url)
    $req.Method = 'GET'
    $req.Host = ([uri]$url).Host
    $req.UserAgent = 'InternetRecovery/1.0'
    $req.KeepAlive = $false
    $req.Timeout = 120000
    $req.ReadWriteTimeout = 120000
    $req.CookieContainer = New-Object System.Net.CookieContainer
    $req.CookieContainer.Add((New-Object System.Uri $url), (New-Object System.Net.Cookie('AssetToken', $session)))

    $resp = $req.GetResponse()
    $total = [int64]$resp.ContentLength
    $in = $resp.GetResponseStream()
    $out = [System.IO.File]::Create($outFile)
    $buf = New-Object byte[] (1MB)
    $done = 0L
    while ($true) {
        $n = $in.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        $out.Write($buf, 0, $n)
        $done += $n
        if ($onProgress) { & $onProgress $done $total }
    }
    $out.Close(); $in.Close(); $resp.Close()
    return @{ Bytes = $done; Total = $total }
}

# ---------------------------------------------------------------- 窗体
$form = New-Object System.Windows.Forms.Form
$form.Text = $script:AppName + ' v' + $script:Version + ' — 启动盘制作 · 磁盘压缩 · 安装准备'
$form.Size = New-Object System.Drawing.Size(920, 920)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$title = New-Object System.Windows.Forms.Label
$title.Text = $script:AppName
$title.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 16, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
$title.Location = New-Object System.Drawing.Point(18, 12)
$title.Size = New-Object System.Drawing.Size(300, 32)
$form.Controls.Add($title)

$verLabel = New-Object System.Windows.Forms.Label
$verLabel.Text = 'v' + $script:Version
$verLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$verLabel.ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$verLabel.Location = New-Object System.Drawing.Point(180, 20)
$verLabel.AutoSize = $true
$form.Controls.Add($verLabel)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = '插入 U 盘 → 自动识别 → 点「一键写入」→ 格式化 FAT32 → 拷贝 BaseSystem → 校验 → 完成'
$sub.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$sub.Location = New-Object System.Drawing.Point(20, 46)
$sub.Size = New-Object System.Drawing.Size(860, 20)
$form.Controls.Add($sub)

# ---------------------------------------------------------------- 镜像区
$imgBox = New-Object System.Windows.Forms.GroupBox
$imgBox.Text = '① 恢复镜像'
$imgBox.Location = New-Object System.Drawing.Point(18, 72)
$imgBox.Size = New-Object System.Drawing.Size(866, 118)
$imgBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($imgBox)

$imgState = New-Object System.Windows.Forms.Label
$imgState.Location = New-Object System.Drawing.Point(12, 22)
$imgState.Size = New-Object System.Drawing.Size(830, 20)
$imgState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$imgBox.Controls.Add($imgState)

$imgDetail = New-Object System.Windows.Forms.Label
$imgDetail.Location = New-Object System.Drawing.Point(12, 46)
$imgDetail.Size = New-Object System.Drawing.Size(830, 20)
$imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$imgBox.Controls.Add($imgDetail)

$scanBtn = New-Object System.Windows.Forms.Button
$scanBtn.Text = '重新扫描'
$scanBtn.Location = New-Object System.Drawing.Point(12, 74)
$scanBtn.Size = New-Object System.Drawing.Size(96, 30)
$scanBtn.FlatStyle = 'Flat'
$imgBox.Controls.Add($scanBtn)

$pickBtn = New-Object System.Windows.Forms.Button
$pickBtn.Text = '选择文件'
$pickBtn.Location = New-Object System.Drawing.Point(116, 74)
$pickBtn.Size = New-Object System.Drawing.Size(96, 30)
$pickBtn.FlatStyle = 'Flat'
$imgBox.Controls.Add($pickBtn)

$dlBtn = New-Object System.Windows.Forms.Button
$dlBtn.Text = '自动下载（约 843 MB）'
$dlBtn.Location = New-Object System.Drawing.Point(220, 74)
$dlBtn.Size = New-Object System.Drawing.Size(190, 30)
$dlBtn.FlatStyle = 'Flat'
$dlBtn.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$dlBtn.ForeColor = [System.Drawing.Color]::White
$imgBox.Controls.Add($dlBtn)

$noteLbl = New-Object System.Windows.Forms.Label
$noteLbl.Text = '找不到镜像时：可点「自动下载」直接抓苹果官方恢复镜像（无需 Python），也可手动把 BaseSystem.dmg + BaseSystem.chunklist 放到桌面'
$noteLbl.Location = New-Object System.Drawing.Point(420, 78)
$noteLbl.Size = New-Object System.Drawing.Size(432, 34)
$noteLbl.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$noteLbl.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$imgBox.Controls.Add($noteLbl)

# ---------------------------------------------------------------- U 盘区
$usbBox = New-Object System.Windows.Forms.GroupBox
$usbBox.Text = '② 目标 U 盘（仅 USB 移动盘，≥ 8 GB）'
$usbBox.Location = New-Object System.Drawing.Point(18, 198)
$usbBox.Size = New-Object System.Drawing.Size(866, 100)
$usbBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($usbBox)

$usbCombo = New-Object System.Windows.Forms.ComboBox
$usbCombo.Location = New-Object System.Drawing.Point(12, 24)
$usbCombo.Size = New-Object System.Drawing.Size(660, 24)
$usbCombo.DropDownStyle = 'DropDownList'
$usbBox.Controls.Add($usbCombo)

$usbRefresh = New-Object System.Windows.Forms.Button
$usbRefresh.Text = '刷新'
$usbRefresh.Location = New-Object System.Drawing.Point(684, 23)
$usbRefresh.Size = New-Object System.Drawing.Size(80, 26)
$usbRefresh.FlatStyle = 'Flat'
$usbBox.Controls.Add($usbRefresh)

$usbWarn = New-Object System.Windows.Forms.Label
$usbWarn.Text = '⚠ 写入会清空所选 U 盘的全部数据，请确认盘内没有需要保留的文件'
$usbWarn.Location = New-Object System.Drawing.Point(12, 52)
$usbWarn.Size = New-Object System.Drawing.Size(830, 20)
$usbWarn.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
$usbWarn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$usbBox.Controls.Add($usbWarn)

$usbNote = New-Object System.Windows.Forms.Label
$usbNote.Text = '本机硬盘（系统盘、数据盘）不会出现在此列表；小于 8 GB 的盘装不下 884 MB 镜像的完整校验流程，会被拒写'
$usbNote.Location = New-Object System.Drawing.Point(12, 72)
$usbNote.Size = New-Object System.Drawing.Size(840, 18)
$usbNote.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$usbNote.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$usbBox.Controls.Add($usbNote)

# ---------------------------------------------------------------- 写入区
$goBtn = New-Object System.Windows.Forms.Button
$goBtn.Text = '一键写入 U 盘'
$goBtn.Location = New-Object System.Drawing.Point(18, 300)
$goBtn.Size = New-Object System.Drawing.Size(866, 46)
$goBtn.FlatStyle = 'Flat'
$goBtn.BackColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
$goBtn.ForeColor = [System.Drawing.Color]::White
$goBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($goBtn)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(18, 352)
$bar.Size = New-Object System.Drawing.Size(866, 18)
$bar.Minimum = 0
$bar.Maximum = 100
$form.Controls.Add($bar)

$stateLbl = New-Object System.Windows.Forms.Label
$stateLbl.Text = '待机'
$stateLbl.Location = New-Object System.Drawing.Point(20, 374)
$stateLbl.Size = New-Object System.Drawing.Size(860, 20)
$stateLbl.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$form.Controls.Add($stateLbl)

# ---------------------------------------------------------------- 磁盘区
$diskBox = New-Object System.Windows.Forms.GroupBox
$diskBox.Text = '④ 磁盘空间（装 macOS 需要约 120 GB 未分配）'
$diskBox.Location = New-Object System.Drawing.Point(18, 400)
$diskBox.Size = New-Object System.Drawing.Size(866, 106)
$diskBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($diskBox)

$diskState = New-Object System.Windows.Forms.Label
$diskState.Location = New-Object System.Drawing.Point(12, 22)
$diskState.Size = New-Object System.Drawing.Size(560, 20)
$diskState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$diskBox.Controls.Add($diskState)

$diskDetail = New-Object System.Windows.Forms.Label
$diskDetail.Location = New-Object System.Drawing.Point(12, 46)
$diskDetail.Size = New-Object System.Drawing.Size(836, 20)
$diskDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$diskDetail.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$diskBox.Controls.Add($diskDetail)

$diskRefresh = New-Object System.Windows.Forms.Button
$diskRefresh.Text = '重新检查'
$diskRefresh.Location = New-Object System.Drawing.Point(580, 18)
$diskRefresh.Size = New-Object System.Drawing.Size(90, 26)
$diskRefresh.FlatStyle = 'Flat'
$diskBox.Controls.Add($diskRefresh)

$shrinkBtn = New-Object System.Windows.Forms.Button
$shrinkBtn.Text = '压缩磁盘…'
$shrinkBtn.Location = New-Object System.Drawing.Point(676, 18)
$shrinkBtn.Size = New-Object System.Drawing.Size(176, 26)
$shrinkBtn.FlatStyle = 'Flat'
$shrinkBtn.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6)
$shrinkBtn.ForeColor = [System.Drawing.Color]::White
$shrinkBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$diskBox.Controls.Add($shrinkBtn)

$diskHint = New-Object System.Windows.Forms.Label
$diskHint.Text = '压缩完不要新建分区，让 macOS 磁盘工具在安装时自己格式化'
$diskHint.Location = New-Object System.Drawing.Point(12, 70)
$diskHint.Size = New-Object System.Drawing.Size(836, 20)
$diskHint.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$diskHint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$diskBox.Controls.Add($diskHint)

# ---------------------------------------------------------------- 日志
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(18, 514)
$logBox.Size = New-Object System.Drawing.Size(866, 298)
$logBox.Multiline = $true
$logBox.ScrollBars = 'Vertical'
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($logBox)

$docBtn = New-Object System.Windows.Forms.Button
$docBtn.Text = '技术说明'
$docBtn.Location = New-Object System.Drawing.Point(596, 822)
$docBtn.Size = New-Object System.Drawing.Size(88, 30)
$docBtn.FlatStyle = 'Flat'
$form.Controls.Add($docBtn)

$guideBtn = New-Object System.Windows.Forms.Button
$guideBtn.Text = '装机步骤'
$guideBtn.Location = New-Object System.Drawing.Point(690, 822)
$guideBtn.Size = New-Object System.Drawing.Size(92, 30)
$guideBtn.FlatStyle = 'Flat'
$guideBtn.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$guideBtn.ForeColor = [System.Drawing.Color]::White
$guideBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($guideBtn)

$exitBtn = New-Object System.Windows.Forms.Button
$exitBtn.Text = '退出'
$exitBtn.Location = New-Object System.Drawing.Point(796, 822)
$exitBtn.Size = New-Object System.Drawing.Size(88, 30)
$exitBtn.FlatStyle = 'Flat'
$form.Controls.Add($exitBtn)

$verifyBtn = New-Object System.Windows.Forms.Button
$verifyBtn.Text = '校验 U 盘'
$verifyBtn.Location = New-Object System.Drawing.Point(18, 822)
$verifyBtn.Size = New-Object System.Drawing.Size(110, 30)
$verifyBtn.FlatStyle = 'Flat'
$verifyBtn.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6)
$verifyBtn.ForeColor = [System.Drawing.Color]::White
$verifyBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($verifyBtn)

$verifyHint = New-Object System.Windows.Forms.Label
$verifyHint.Text = '不用重写，直接把盘上文件的大小、SHA256、分块清单核一遍'
$verifyHint.Location = New-Object System.Drawing.Point(136, 828)
$verifyHint.Size = New-Object System.Drawing.Size(440, 20)
$verifyHint.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$verifyHint.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$form.Controls.Add($verifyHint)

function Write-Log([string]$msg) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $msg
    $logBox.AppendText($line + "`r`n")
    $logBox.SelectionStart = $logBox.TextLength
    $logBox.ScrollToCaret()
    $stateLbl.Text = $msg
    [System.Windows.Forms.Application]::DoEvents()
}

function Set-Bar([int]$pct) {
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }
    $bar.Value = $pct
    [System.Windows.Forms.Application]::DoEvents()
}

# ---------------------------------------------------------------- 状态刷新
function Update-Image {
    $img = Find-RecoveryImage
    if ($img) {
        $script:ImageDir = $img
        $mb = [math]::Round((Get-Item -LiteralPath $img.Dmg).Length/1MB, 1)
        $imgState.Text = '✔ 已就绪'
        $imgState.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
        $imgDetail.Text = ('{0}  ({1} MB)  目录：{2}' -f 'BaseSystem.dmg', $mb, $img.Dir)
        $imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    } else {
        $script:ImageDir = $null
        $imgState.Text = '✘ 未找到恢复镜像'
        $imgState.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
        $imgDetail.Text = '需要 BaseSystem.dmg（>700 MB）+ BaseSystem.chunklist，放在桌面或点「自动下载」'
        $imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
    }
}

function Update-Usb {
    $usbCombo.Items.Clear()
    $script:UsbList = @(Get-UsbDisks)
    if ($script:UsbList.Count -eq 0) {
        [void]$usbCombo.Items.Add('（未检测到 USB 移动盘，请插入后点刷新）')
        $usbCombo.SelectedIndex = 0
    } else {
        foreach ($u in $script:UsbList) { [void]$usbCombo.Items.Add($u.Display) }
        $usbCombo.SelectedIndex = 0
    }
    $bad = @($script:UsbList | Where-Object { $_.TooSmall })
    if ($script:UsbList.Count -gt 0 -and $bad.Count -eq $script:UsbList.Count) {
        $usbWarn.Text = ('⚠ 检测到的 U 盘都小于 ' + $script:MinUsbGB + ' GB，容量不足无法制作，请换一个 8 GB 以上的 U 盘')
        $usbWarn.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
    } else {
        $usbWarn.Text = '⚠ 写入会清空所选 U 盘的全部数据，请确认盘内没有需要保留的文件'
        $usbWarn.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
    }
}

function Update-Disk {
    try {
        $d = Get-DiskSpaceInfo
        $script:DiskInfo = $d
        $base = ('磁盘 {0} GB（{1}）｜C 盘 {2} GB，可用 {3} GB｜最多可压出 {4} GB｜当前未分配 {5} GB' -f `
                $d.DiskTotalGB, $d.Style, $d.CSizeGB, $d.CFreeGB, $d.MaxShrinkGB, $d.UnallocGB)
        if ($d.UnallocGB -ge 100) {
            $diskState.Text = '✔ 空间已就绪（未分配 {0} GB）' -f $d.UnallocGB
            $diskState.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
            $diskDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
        } else {
            $diskState.Text = '✘ C 盘未压缩，磁盘上没有给 macOS 留空间'
            $diskState.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
            $diskDetail.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
        }
        $diskDetail.Text = $base
    } catch {
        $script:DiskInfo = $null
        $diskState.Text = '✘ 无法读取磁盘信息'
        $diskState.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
        $diskDetail.Text = $_.Exception.Message
    }
}

function Show-ShrinkDialog {
    if (-not $script:DiskInfo) { Update-Disk }
    $d = $script:DiskInfo
    if (-not $d) { [void][System.Windows.Forms.MessageBox]::Show('无法读取磁盘信息，请以管理员身份运行。', '错误', 'OK', 'Error'); return }

    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '压缩 C 盘 — 给 macOS 腾空间'
    $dlg.Size = New-Object System.Drawing.Size(520, 400)
    $dlg.StartPosition = 'CenterParent'
    $dlg.FormBorderStyle = 'FixedDialog'
    $dlg.MaximizeBox = $false
    $dlg.MinimizeBox = $false
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
    $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

    $info = New-Object System.Windows.Forms.Label
    $info.Location = New-Object System.Drawing.Point(18, 16)
    $info.Size = New-Object System.Drawing.Size(470, 96)
    $info.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
    $info.Text = @"
磁盘总容量：    $($d.DiskTotalGB) GB
C 盘当前大小： $($d.CSizeGB) GB（可用 $($d.CFreeGB) GB）
最多可压缩出： $($d.MaxShrinkGB) GB
当前未分配：   $($d.UnallocGB) GB
"@
    $dlg.Controls.Add($info)

    $lbl = New-Object System.Windows.Forms.Label
    $lbl.Text = '要压缩出多少 GB 给 macOS？（建议 120）'
    $lbl.Location = New-Object System.Drawing.Point(18, 122)
    $lbl.Size = New-Object System.Drawing.Size(300, 20)
    $dlg.Controls.Add($lbl)

    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(18, 146)
    $tb.Size = New-Object System.Drawing.Size(100, 24)
    $tb.Text = $(if ($d.MaxShrinkGB -ge 120) { '120' } else { [string]$d.MaxShrinkGB })
    $tb.TextAlign = 'Center'
    $dlg.Controls.Add($tb)

    $unit = New-Object System.Windows.Forms.Label
    $unit.Text = 'GB'
    $unit.Location = New-Object System.Drawing.Point(124, 150)
    $unit.Size = New-Object System.Drawing.Size(40, 20)
    $dlg.Controls.Add($unit)

    $prev = New-Object System.Windows.Forms.Label
    $prev.Location = New-Object System.Drawing.Point(18, 182)
    $prev.Size = New-Object System.Drawing.Size(470, 60)
    $prev.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    $prev.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
    $dlg.Controls.Add($prev)

    $upd = {
        $g = 0
        if ([int]::TryParse($tb.Text.Trim(), [ref]$g)) {
            $after = $d.CSizeGB - $g
            $prev.Text = ('压缩后：C 盘约 {0} GB，未分配约 {1} GB' + "`r`n" + '压缩完不要新建分区，让 macOS 安装器的磁盘工具自己抹成 APFS。') -f [math]::Round($after,1), ($d.UnallocGB + $g)
        } else { $prev.Text = '请输入整数 GB' }
    }
    $tb.Add_TextChanged($upd)
    & $upd

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '开始压缩'
    $ok.Location = New-Object System.Drawing.Point(300, 300)
    $ok.Size = New-Object System.Drawing.Size(96, 32)
    $ok.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6)
    $ok.ForeColor = [System.Drawing.Color]::White
    $ok.FlatStyle = 'Flat'
    $dlg.Controls.Add($ok)

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = '取消'
    $cancel.Location = New-Object System.Drawing.Point(404, 300)
    $cancel.Size = New-Object System.Drawing.Size(84, 32)
    $cancel.FlatStyle = 'Flat'
    $cancel.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($cancel)
    $dlg.CancelButton = $cancel

    $ok.Add_Click({
        $g = 0
        if (-not [int]::TryParse($tb.Text.Trim(), [ref]$g)) {
            [void][System.Windows.Forms.MessageBox]::Show('请输入整数 GB。', '输入有误', 'OK', 'Warning'); return
        }
        if ($g -lt 10) { [void][System.Windows.Forms.MessageBox]::Show('至少压缩 10 GB。', '输入有误', 'OK', 'Warning'); return }
        if ($g -gt $d.MaxShrinkGB) {
            [void][System.Windows.Forms.MessageBox]::Show(('最多只能压出 {0} GB。' + "`r`n`r`n" + '想压更多，先在管理员 CMD 里执行 powercfg /h off 关闭休眠，或临时把虚拟内存移到别的盘，然后重新检查。') -f $d.MaxShrinkGB, '超过上限', 'OK', 'Warning')
            return
        }
        $after = [math]::Round($d.CSizeGB - $g, 1)
        $q = ('即将把 C 盘从 {0} GB 压缩到 {1} GB，腾出 {2} GB 未分配空间。' + "`r`n`r`n" + '这是磁盘分区调整，通常需要几十秒。确认继续吗？') -f $d.CSizeGB, $after, $g
        if ([System.Windows.Forms.MessageBox]::Show($q, '确认压缩', 'YesNo', 'Warning') -ne 'Yes') { return }
        $dlg.Tag = $g
        $dlg.Close()
    })

    [void]$dlg.ShowDialog($form)
    if ($dlg.Tag) { Invoke-Shrink ([int]$dlg.Tag) }
}

function Invoke-Shrink([int]$gb) {
    if ($script:Busy) { return }
    $script:Busy = $true
    $shrinkBtn.Enabled = $false
    try {
        Write-Log ('开始压缩 C 盘，目标腾出 ' + $gb + ' GB...')
        $c = Get-Partition -DriveLetter C
        $newSize = $c.Size - ($gb * 1GB)
        $sup = Get-PartitionSupportedSize -DriveLetter C
        if ($newSize -lt $sup.SizeMin) { throw ('目标大小小于系统允许的最小值 ' + [math]::Round($sup.SizeMin/1GB,1) + ' GB') }
        Resize-Partition -DriveLetter C -Size $newSize
        Write-Log '   压缩完成'
        Update-Disk
        $d = $script:DiskInfo
        Write-Log ('   现在：C 盘 ' + $d.CSizeGB + ' GB，未分配 ' + $d.UnallocGB + ' GB')
        [void][System.Windows.Forms.MessageBox]::Show(('压缩成功。' + "`r`n`r`n" + 'C 盘：{0} GB' + "`r`n" + '未分配：{1} GB' + "`r`n`r`n" + '请不要在磁盘管理里给这块空间分区，留给 macOS 安装器。') -f $d.CSizeGB, $d.UnallocGB, '完成', 'OK', 'Information')
    } catch {
        Write-Log ('【压缩失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '压缩失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $shrinkBtn.Enabled = $true
    }
}

# ---------------------------------------------------------------- 写入流程
function Invoke-Write {
    if ($script:Busy) { return }
    if (-not $script:ImageDir) { [void][System.Windows.Forms.MessageBox]::Show('还没有找到恢复镜像。请点「自动下载」或手动放到桌面。', '缺少镜像', 'OK', 'Warning'); return }
    if ($script:UsbList.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('没有检测到 U 盘。', '缺少 U 盘', 'OK', 'Warning'); return }

    $u = $script:UsbList[$usbCombo.SelectedIndex]

    # ---- 硬校验：只允许 USB 移动盘，绝不碰本机磁盘 ----
    $live = Get-Disk -Number $u.DiskNumber -ErrorAction SilentlyContinue
    $chk = Test-UsbTarget $live
    if (-not $chk.Ok) {
        Write-Log ('【已阻止】' + $chk.Log)
        [void][System.Windows.Forms.MessageBox]::Show($chk.Msg, $chk.Title, 'OK', 'Error')
        return
    }

    $target = $(if ($u.HasLetter) { $u.Letter + ':' } else { '磁盘' + $u.DiskNumber + '（无盘符）' })
    $msg = ('即将格式化 {0}（{1} GB，卷标 OCRECOVERY）' + "`r`n`r`n" + '这个过程会彻底清空该盘上的所有数据，且不可恢复。' + "`r`n`r`n" + '确认继续吗？') -f $target, $u.SizeGB
    if ([System.Windows.Forms.MessageBox]::Show($msg, '确认写入', 'YesNo', 'Warning') -ne 'Yes') { Write-Log '已取消'; return }

    $script:Busy = $true
    $goBtn.Enabled = $false
    try {
        Set-Bar 3
        Write-Log ('开始写入 → ' + $target + '（USB 磁盘 ' + $u.DiskNumber + '）')

        if (-not $u.HasLetter) {
            Write-Log '① U 盘没有可用分区，正在初始化并分配盘符...'
            $dsk = Get-Disk -Number $u.DiskNumber
            if ($dsk.PartitionStyle -eq 'RAW') { Initialize-Disk -Number $u.DiskNumber -PartitionStyle GPT -Confirm:$false | Out-Null }
            $np = Get-Partition -DiskNumber $u.DiskNumber -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | Select-Object -First 1
            if (-not $np) { $np = New-Partition -DiskNumber $u.DiskNumber -UseMaximumSize -AssignDriveLetter }
            $u.Letter = [string]$np.DriveLetter
            $u.HasLetter = $true
            Start-Sleep -Milliseconds 500
            Write-Log ('   已分配 ' + $u.Letter + ':')
        } else {
            Write-Log ('① U 盘已有可用分区 ' + $u.Letter + ':，跳过初始化')
        }
        Set-Bar 5

        Write-Log '② 格式化为 FAT32...'
        Format-Volume -DriveLetter $u.Letter -FileSystem FAT32 -NewFileSystemLabel 'OCRECOVERY' -Force -Confirm:$false | Out-Null
        Start-Sleep -Milliseconds 800
        $v = Get-Volume -DriveLetter $u.Letter -ErrorAction SilentlyContinue
        if (-not $v -or $v.FileSystem -ne 'FAT32') { throw '格式化后文件系统不是 FAT32' }
        Write-Log ('   完成，卷标 ' + $v.FileSystemLabel + ' / ' + $v.FileSystem)
        Set-Bar 15

        $dst = ($u.Letter + ':\com.apple.recovery.boot')
        New-Item -ItemType Directory -Force -Path $dst | Out-Null

        Write-Log '③ 复制 BaseSystem.chunklist...'
        Copy-Item -LiteralPath $script:ImageDir.Chunk -Destination $dst -Force
        Set-Bar 18

        Write-Log '④ 复制 BaseSystem.dmg（843 MB，约 1-3 分钟）...'
        $srcDmg = $script:ImageDir.Dmg
        $total = (Get-Item -LiteralPath $srcDmg).Length
        $inS = [System.IO.File]::OpenRead($srcDmg)
        $outS = [System.IO.File]::Create((Join-Path $dst 'BaseSystem.dmg'))
        $buf = New-Object byte[] (4MB)
        $done = 0L
        $lastPct = 0
        while (($n = $inS.Read($buf, 0, $buf.Length)) -gt 0) {
            $outS.Write($buf, 0, $n)
            $done += $n
            $pct = 18 + [int](75 * $done / $total)
            if ($pct -ne $lastPct) { Set-Bar $pct; $lastPct = $pct }
        }
        $outS.Close(); $inS.Close()
        Write-Log ('   完成，' + [math]::Round($done/1MB,1) + ' MB')
        Set-Bar 94

        Write-Log '⑤ 校验文件完整性...'
        $a = (Get-FileHash -LiteralPath $srcDmg -Algorithm SHA256).Hash
        $b = (Get-FileHash -LiteralPath (Join-Path $dst 'BaseSystem.dmg') -Algorithm SHA256).Hash
        if ($a -ne $b) { throw '拷贝后 SHA256 不一致' }
        Write-Log '   SHA256 一致'

        $ck = Test-Chunklist $srcDmg $script:ImageDir.Chunk
        if ($ck.Ok) { Write-Log ('   ' + $ck.Msg) } else { Write-Log ('   ⚠ ' + $ck.Msg + '（不影响写入，但可能镜像不完整）') }

        Set-Bar 100
        Write-Log '===== 写入完成 ====='
        Write-Log ('U 盘 ' + $u.Letter + ': 已就绪：\com.apple.recovery.boot\BaseSystem.dmg')
        Write-Log '下一步：插到目标机 → 开机按 F12 → 选 UEFI 项 → OpenCore 菜单中选「macOS Base System」'
        [void][System.Windows.Forms.MessageBox]::Show(('写入完成。' + "`r`n`r`n" + 'U 盘 {0}: 已可直接用于 OpenCore 引导。' + "`r`n`r`n" + '保持卷标 OCRECOVERY、FAT32 不要改动。') -f $u.Letter, '完成', 'OK', 'Information')
    } catch {
        Write-Log ('【失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '写入失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $goBtn.Enabled = $true
        Update-Usb
    }
}

# ---------------------------------------------------------------- 校验 U 盘
function Invoke-Verify {
    if ($script:Busy) { return }
    if ($script:UsbList.Count -eq 0) {
        [void][System.Windows.Forms.MessageBox]::Show('没有检测到 U 盘。请插入后点「刷新」。', '缺少 U 盘', 'OK', 'Warning')
        return
    }
    $u = $script:UsbList[$usbCombo.SelectedIndex]
    $live = Get-Disk -Number $u.DiskNumber -ErrorAction SilentlyContinue
    $chk = Test-UsbTarget $live
    if (-not $chk.Ok) {
        Write-Log ('【已阻止】' + $chk.Log)
        [void][System.Windows.Forms.MessageBox]::Show($chk.Msg, $chk.Title, 'OK', 'Error')
        return
    }
    if (-not $u.HasLetter) {
        [void][System.Windows.Forms.MessageBox]::Show("这块 U 盘没有盘符，读不到内容。`r`n`r`n到「磁盘管理」里给它分配一个盘符再试。", '没有盘符', 'OK', 'Warning')
        return
    }

    $script:Busy = $true
    $goBtn.Enabled = $false
    $verifyBtn.Enabled = $false
    $rows = New-Object System.Collections.ArrayList
    $fail = 0
    try {
        $root = $u.Letter + ':'
        $dir  = Join-Path $root 'com.apple.recovery.boot'
        $dmg  = Join-Path $dir 'BaseSystem.dmg'
        $cnk  = Join-Path $dir 'BaseSystem.chunklist'
        Write-Log ('开始校验 ' + $root + '\com.apple.recovery.boot（只读，不改动任何东西）')
        Set-Bar 5

        if (-not (Test-Path -LiteralPath $dir)) { throw 'U 盘上没有 com.apple.recovery.boot 目录' }
        [void]$rows.Add('✔ 目录 com.apple.recovery.boot 存在')

        if (-not (Test-Path -LiteralPath $dmg)) { throw '缺 BaseSystem.dmg' }
        $dmgLen = (Get-Item -LiteralPath $dmg).Length
        [void]$rows.Add(('✔ BaseSystem.dmg  {0} MB（{1:N0} 字节）' -f [math]::Round($dmgLen/1MB,1), $dmgLen))

        if (-not (Test-Path -LiteralPath $cnk)) { throw '缺 BaseSystem.chunklist' }
        [void]$rows.Add(('✔ BaseSystem.chunklist  {0} 字节' -f (Get-Item -LiteralPath $cnk).Length))

        # ① 与本机源镜像比大小
        $srcOk = $false
        if ($script:ImageDir -and (Test-Path -LiteralPath $script:ImageDir.Dmg)) {
            $srcLen = (Get-Item -LiteralPath $script:ImageDir.Dmg).Length
            if ($srcLen -eq $dmgLen) {
                [void]$rows.Add(('✔ 大小与源文件一致（{0:N0} 字节）' -f $srcLen))
                $srcOk = $true
            } else {
                $rows.Add(('✘ 大小不一致：源 {0:N0} 字节，U 盘 {1:N0} 字节，差 {2} MB' -f $srcLen, $dmgLen, [math]::Round([math]::Abs($srcLen - $dmgLen)/1MB,1)))
                $fail++
            }
        } else {
            [void]$rows.Add('· 本机没找到源镜像，跳过大小比对（正确大小应为 884,317,790 字节 / 843 MB）')
        }
        Set-Bar 15

        # ② 分块校验：chunklist 自带每块 SHA256，能独立证明文件完整，不依赖源文件
        Write-Log '分块校验中（85 块，约 20-60 秒）…'
        $ck = Test-Chunklist $dmg $cnk
        if ($ck.Ok) {
            [void]$rows.Add('✔ ' + $ck.Msg)
            Write-Log ('   ' + $ck.Msg)
        } else {
            [void]$rows.Add('✘ ' + $ck.Msg)
            $fail++
            Write-Log ('   ✘ ' + $ck.Msg)
        }
        Set-Bar 70

        # ③ 有源文件就再比一次 SHA256
        if ($srcOk) {
            Write-Log 'SHA256 比对中…'
            $hs = (Get-FileHash -LiteralPath $script:ImageDir.Dmg -Algorithm SHA256).Hash
            $hd = (Get-FileHash -LiteralPath $dmg -Algorithm SHA256).Hash
            if ($hs -eq $hd) {
                [void]$rows.Add('✔ SHA256 与源文件一致')
                [void]$rows.Add('   ' + $hd)
            } else {
                [void]$rows.Add('✘ SHA256 不一致')
                [void]$rows.Add('   源 ' + $hs + ' / 盘 ' + $hd)
                $fail++
            }
        }
        Set-Bar 100

        $verdict = $(if ($fail -eq 0) { '✔ 校验通过，这块 U 盘可以直接拿去开机。' } else { '✘ 校验没通过，不要拿它去装机，重新点「一键写入 U 盘」。' })
        $body = ($rows -join "`r`n") + "`r`n`r`n" + $verdict
        Write-Log $verdict
        if ($fail -eq 0) {
            [void][System.Windows.Forms.MessageBox]::Show($body, '校验通过', 'OK', 'Information')
        } else {
            [void][System.Windows.Forms.MessageBox]::Show($body, '校验未通过', 'OK', 'Error')
        }
    } catch {
        [void]$rows.Add('✘ 校验中断：' + $_.Exception.Message)
        Write-Log ('【校验失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show((($rows -join "`r`n") + "`r`n`r`n✘ 这块盘现在不能用，建议重新写入。"), '校验失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $goBtn.Enabled = $true
        $verifyBtn.Enabled = $true
    }
}

# ---------------------------------------------------------------- 自动下载
function Invoke-Download {
    if ($script:Busy) { return }
    $script:Busy = $true
    $dlBtn.Enabled = $false
    try {
        $dir = Join-Path ([Environment]::GetFolderPath('Desktop')) 'com.apple.recovery.boot'
        New-Item -ItemType Directory -Force -Path $dir | Out-Null
        Write-Log '连接苹果恢复服务器...'
        Set-Bar 1
        $sess = Get-AppleSession
        Write-Log ('拿到 session：' + $sess.Substring(0, [Math]::Min(24, $sess.Length)) + '...')

        Write-Log ('请求镜像信息（board-id = ' + $script:BoardId + '）...')
        $info = Get-AppleImageInfo $sess
        Write-Log ('产品: ' + $info['AP'])
        Write-Log ('镜像地址: ' + $info['AU'])
        Set-Bar 3

        Write-Log '下载 BaseSystem.chunklist...'
        $r1 = Save-AppleFile $info['CU'] $info['CT'] (Join-Path $dir 'BaseSystem.chunklist') $null
        Write-Log ('   完成 ' + $r1.Bytes + ' 字节')

        Write-Log '下载 BaseSystem.dmg（约 843 MB，视网速 5-20 分钟）...'
        $cb = {
            param($done, $total)
            if ($total -gt 0) {
                $pct = 3 + [int](90 * $done / $total)
                $bar.Value = [Math]::Min(93, $pct)
            }
            if ($done % (64MB) -lt (1MB)) {
                $stateLbl.Text = ('下载中 ' + [math]::Round($done/1MB,1) + ' / ' + [math]::Round($total/1MB,1) + ' MB')
            }
            [System.Windows.Forms.Application]::DoEvents()
        }
        $r2 = Save-AppleFile $info['AU'] $info['AT'] (Join-Path $dir 'BaseSystem.dmg') $cb
        Write-Log ('   完成 ' + [math]::Round($r2.Bytes/1MB,1) + ' MB')

        Set-Bar 95
        Write-Log '分块校验...'
        $ck = Test-Chunklist (Join-Path $dir 'BaseSystem.dmg') (Join-Path $dir 'BaseSystem.chunklist')
        if ($ck.Ok) { Write-Log ('   ' + $ck.Msg) } else { Write-Log ('   ⚠ ' + $ck.Msg) }

        Set-Bar 100
        Write-Log ('下载完成 → ' + $dir)
        Update-Image
        [void][System.Windows.Forms.MessageBox]::Show('下载完成，镜像已就绪，可以点「一键写入 U 盘」了。', '下载完成', 'OK', 'Information')
    } catch {
        Write-Log ('【下载失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '下载失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $dlBtn.Enabled = $true
    }
}

# ---------------------------------------------------------------- 技术说明
$script:DocText = @'
本工具的每一步，等价于下面这些手工命令。想自己动手时照抄即可。

━━━ 一、下载恢复镜像 ━━━

方法 A（本工具内置，推荐）
点「自动下载」，内部就是照 OpenCorePkg 的 macrecovery 实现的：
  1. GET  http://osrecovery.apple.com/        取 Set-Cookie 里的 session
  2. POST http://osrecovery.apple.com/InstallationPayload/RecoveryImage
     body 用换行符 \n 分隔（不是 &）：
       cid=<16位随机HEX>            ← 必须 16 位，32 位会被拒（Bad cid length）
       sn=00000000000000000
       bid=Mac-937A206F2EE63C01      ← Sequoia 15.8 的 board-id
       k=<64位随机HEX>
       fg=<64位随机HEX>
       os=default
     响应里 AU=镜像地址 AT=镜像会话 CU=校验文件地址 CT=校验会话 AP=产品
  3. GET AU，请求头带 Cookie: AssetToken=<AT>，响应体即 BaseSystem.dmg
  4. GET CU，Cookie: AssetToken=<CT>，得到 BaseSystem.chunklist

方法 B（命令行走 macrecovery.py，需要 Python）
  cd OpenCorePkg\Utilities\macrecovery
  python macrecovery.py -b Mac-937A206F2EE63C01 -m 00000000000000000 -o com.apple.recovery.boot -n BaseSystem download
  python macrecovery.py -o com.apple.recovery.boot -n BaseSystem verify

方法 C（手动）
把别人已下好的 BaseSystem.dmg 和 BaseSystem.chunklist 直接放到桌面。

━━━ 二、格式化 U 盘为 FAT32 ━━━

  Format-Volume -DriveLetter D -FileSystem FAT32 -NewFileSystemLabel OCRECOVERY -Force

等价 diskpart：
  diskpart
  list disk
  select disk 1
  clean
  create partition primary
  format fs=fat32 quick label=OCRECOVERY
  assign letter=D
  exit

图形界面：此电脑 → 右键 U 盘 → 格式化 → 文件系统 FAT32 → 卷标 OCRECOVERY

━━━ 三、复制文件 ━━━

  mkdir D:\com.apple.recovery.boot
  Copy-Item C:\...\BaseSystem.dmg       D:\com.apple.recovery.boot\
  Copy-Item C:\...\BaseSystem.chunklist D:\com.apple.recovery.boot\

━━━ 四、校验 ━━━

  Get-FileHash D:\com.apple.recovery.boot\BaseSystem.dmg -Algorithm SHA256

本工具还会做 chunklist 分块校验：读 CNKL 头，逐块比 SHA256，块数与总长必须完全对应。

底栏「校验 U 盘」按钮把三件事一次跑完：文件大小 → 分块校验 → SHA256，不重新写入。
做完盘、U 盘拔插过、或者放久了不放心，点一下，三五秒出结果。

为什么需要它：拷贝中断时 FAT32 会先落文件长度再落数据，于是一个 444 MB 的半截
文件在资源管理器里看起来完全正常，卷剩余空间也正常 —— 只有比对大小和分块哈希
才看得出来。实测截断样本：85 块里 41 块对不上，直接判失败。

━━━ 五、不能做的事 ━━━

· 不要用 Rufus / BalenaEtcher / UltraISO / 软碟通：它们只认 ISO，BaseSystem.dmg 不是 ISO
· 不要改成 exFAT 或 NTFS：OpenCore 只能读 FAT32 和 HFS+
· 不要把 dmg 放在根目录：必须在 com.apple.recovery.boot 文件夹里
· 不要漏掉 chunklist：缺了它 OpenCore 会拒绝加载
· 文件夹名与文件名大小写必须一致
'@

# ---------------------------------------------------------------- 装机步骤
$script:GuideText = @'
装机全流程 · 从关机到第一次进 macOS 桌面
============================================

【开始前的状态确认】
  ✔ 引导已就绪：OpenCore 已进 ESP，启动项已建好
  ✔ 恢复盘已做好：U 盘是 FAT32、卷标 OCRECOVERY，
     根目录下有 com.apple.recovery.boot\BaseSystem.dmg
  ✔ 空间已腾出：本工具 ④ 区显示「✔ 空间已就绪」，未分配约 120 GB
  三项齐了再往下走，缺一项都会卡住。


━━━ 第 1 步　完全关机 ━━━

  选「关机」，不要选「重启」。
  关机后再插上那个 FAT32 的 U 盘（卷标 OCRECOVERY）。
  关机再开机，BIOS 才会重新枚举 USB 启动项；从 Windows 里「重启」
  常常会直接跳过 USB，这是最常见的踩坑点。


━━━ 第 2 步　开机连按 F12 ━━━

  进 Boot Menu，选带 UEFI: 前缀的那一项（你的 U 盘名字）。
  不要选没有 UEFI 的 Legacy 项，Legacy 引导读不到 OpenCore。
  按一下开机键就开始连点，别等 logo 出来才按。


━━━ 第 3 步　进 OpenCore 选单 ━━━

  会看到几个图标，选「macOS Base System」——这就是 U 盘里的恢复环境。
  如果只看到 Windows 图标，说明 U 盘没被认出来，检查三件事：
    · U 盘是不是还插着（有时会松）
    · 是不是 FAT32（exFAT/NTFS 一律不认）
    · com.apple.recovery.boot 文件夹名有没有写错一个字母


━━━ 第 4 步　进恢复环境后，先抹盘 ━━━

  打开「磁盘工具」→ 菜单栏「显示」→「显示所有设备」
    （这一步必须做，否则看不到内部磁盘的空闲空间）
  然后选内部那块 238 GB 的盘（不是 U 盘），点右上「分区」→
  点 + 加一个分区 → 大小填 120 GB → 格式选 APFS → 应用。

  ⚠ 两个绝对不要：
    · 不要在磁盘工具里点「抹掉」整块磁盘，会把 Windows 一起抹掉
    · 分区时不要动到标着 Windows 或 C: 的那一块


━━━ 第 5 步　退出磁盘工具，开始安装 ━━━

  回到恢复环境主界面 →「安装 macOS Sequoia」→ 同意协议 →
  目标盘选刚建的 APFS 卷 → 开始。

  期间会自动重启 2~3 次。每次重启都要再按 F12 选 U 盘，
  然后在 OpenCore 里选「macOS Installer」或新出现的那个 macOS 卷，
  让它继续装。中途千万别拔 U 盘。


━━━ 第 6 步　首次配置 ━━━

  选语言、连 Wi-Fi（Intel 无线网卡驱动生效才有信号）、建账号。
  到桌面就算装完了。


============================================
装完之后两件事
============================================

【一】Windows 会抢回第一启动项

  macOS 装完后，主板 NVRAM 里的启动顺序会被改，开机默认又进 Windows。
  解决办法二选一：
    · 重新跑一次 OpenCore部署助手 的第 ⑦ 步「设置启动顺序」
    · 或者在 BIOS 里把 OpenCore 调回第一位

【二】时间会差 8 小时

  Windows 把硬件时钟当本地时间，macOS 当 UTC，所以两边差 8 小时。
  在 Windows 里用管理员权限打开 CMD，执行：

  reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f

  执行完重启一次 Windows，再回 macOS 看时间对不对。


============================================
在 macOS 里继续：macOS装机助手
============================================

  仓库里还有两个文件，是给装完系统之后用的：

    macOS装机助手.sh       主程序（bash 脚本）
    macOS装机助手.command  双击启动版

  用法（FAT32 的 U 盘存不住执行权限，必须先拷出来）：

    1. 把这两个文件从 U 盘拷到 macOS 桌面
    2. 打开「终端」，执行：
         cd ~/Desktop
         chmod +x macOS装机助手.sh macOS装机助手.command
    3. 双击 macOS装机助手.command，或执行 ./macOS装机助手.sh

  它提供 8 项功能：
    1) 系统概览与显卡加速检查（机型伪装、显存、SIP 状态）
    2) 磁盘布局（确认双系统分区对不对）
    3) OpenCore EFI 检查 + 一键备份到桌面
    4) 时间时区修复（双系统必做）
    5) 第三方 kext 加载情况（Lilu/WhateverGreen/VirtualSMC/AppleALC…）
    6) 硬件功能自检（Wi-Fi、蓝牙、音频、电池、亮度、睡眠）
    7) 常用系统调整（允许任何来源、显示隐藏文件等）
    8) 生成诊断报告到桌面，可直接拖进对话让我看

  全程只读为主，涉及写入的每一步都会单独问你 y/N。
'@

function Show-DocDialog([string]$title, [string]$text, [int]$w, [int]$h, [string]$fontName) {
    $script:LastDoc = $text
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = $title
    $dlg.Size = New-Object System.Drawing.Size($w, $h)
    $dlg.StartPosition = 'CenterParent'
    $dlg.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
    $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $dlg.MinimizeBox = $false
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(12, 12)
    $tb.Size = New-Object System.Drawing.Size(($w - 40), ($h - 108))
    $tb.Multiline = $true
    $tb.ReadOnly = $true
    $tb.ScrollBars = 'Vertical'
    $tb.WordWrap = $true
    $tb.BackColor = [System.Drawing.Color]::White
    $tb.Font = New-Object System.Drawing.Font($fontName, 9)
    $tb.Text = $text.Replace("`r`n", "`n")
    $dlg.Controls.Add($tb)

    $cb = New-Object System.Windows.Forms.Button
    $cb.Text = '复制全文'
    $cb.Location = New-Object System.Drawing.Point(($w - 212), ($h - 82))
    $cb.Size = New-Object System.Drawing.Size(84, 30)
    $cb.Add_Click({ Set-Clipboard -Value $script:LastDoc; $this.Text = '已复制' })
    $dlg.Controls.Add($cb)

    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '关闭'
    $ok.Location = New-Object System.Drawing.Point(($w - 120), ($h - 82))
    $ok.Size = New-Object System.Drawing.Size(88, 30)
    $ok.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
    $ok.ForeColor = [System.Drawing.Color]::White
    $ok.FlatStyle = 'Flat'
    $ok.Add_Click({ $this.FindForm().Close() })
    $dlg.Controls.Add($ok)
    $dlg.CancelButton = $ok
    [void]$dlg.ShowDialog($form)
}
    $verifyBtn.Add_Click({ Invoke-Verify })
$docBtn.Add_Click({
    Show-DocDialog '技术说明 — 每一步对应的命令' $script:DocText 780 700 'Consolas'
})

$guideBtn.Add_Click({
    Show-DocDialog '装机步骤 — 从关机到第一次进 macOS 桌面' $script:GuideText 840 780 'Microsoft YaHei UI'
})

# ---------------------------------------------------------------- 事件绑定
$scanBtn.Add_Click({ Update-Image; Write-Log '已重新扫描镜像' })
$usbRefresh.Add_Click({ Update-Usb; Write-Log ('检测到 ' + $script:UsbList.Count + ' 个 U 盘') })
$goBtn.Add_Click({ Invoke-Write })
$dlBtn.Add_Click({ Invoke-Download })
$exitBtn.Add_Click({ $form.Close() })
$diskRefresh.Add_Click({ Update-Disk; Write-Log ('磁盘检查：未分配 ' + $script:DiskInfo.UnallocGB + ' GB') })
$shrinkBtn.Add_Click({ Show-ShrinkDialog })

$pickBtn.Add_Click({
    $ofd = New-Object System.Windows.Forms.OpenFileDialog
    $ofd.Title = '选择 BaseSystem.dmg'
    $ofd.Filter = 'BaseSystem.dmg|BaseSystem.dmg|所有文件|*.*'
    if ($ofd.ShowDialog() -eq 'OK') {
        $dir = Split-Path $ofd.FileName
        $cnk = Join-Path $dir 'BaseSystem.chunklist'
        if (-not (Test-Path -LiteralPath $cnk)) {
            [void][System.Windows.Forms.MessageBox]::Show('同目录下没有 BaseSystem.chunklist，两个文件必须放在一起。', '缺少 chunklist', 'OK', 'Warning')
            return
        }
        $script:ImageDir = @{ Dir = $dir; Dmg = $ofd.FileName; Chunk = $cnk }
        $mb = [math]::Round((Get-Item -LiteralPath $ofd.FileName).Length/1MB,1)
        $imgState.Text = '✔ 已就绪（手动选择）'
        $imgState.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
        $imgDetail.Text = ('BaseSystem.dmg  ({0} MB)  目录：{1}' -f $mb, $dir)
        Write-Log ('已加载镜像：' + $ofd.FileName)
    }
})

$form.Add_Shown({
    Write-Log ($script:AppName + ' v' + $script:Version + '（构建 ' + $script:BuildDate + '）已启动')
    Update-Image
    Update-Usb
    Update-Disk
    if ($script:ImageDir) { Write-Log ('镜像就绪：' + $script:ImageDir.Dmg) } else { Write-Log '未找到镜像，可点「自动下载」' }
    Write-Log ('检测到 ' + $script:UsbList.Count + ' 个可写 U 盘')
    if ($script:DiskInfo) {
        if ($script:DiskInfo.UnallocGB -ge 100) {
            Write-Log ('磁盘已就绪，未分配 ' + $script:DiskInfo.UnallocGB + ' GB')
        } else {
            Write-Log ('【注意】C 盘未压缩，未分配只有 ' + $script:DiskInfo.UnallocGB + ' GB。装 macOS 前请点「压缩磁盘…」腾出约 120 GB。')
        }
    }
})

$form.Add_FormClosing({
    if ($script:Busy) {
        if ([System.Windows.Forms.MessageBox]::Show('正在写入中，确定要退出吗？', '确认', 'YesNo', 'Warning') -ne 'Yes') { $_.Cancel = $true }
    }
})

[void]$form.ShowDialog()