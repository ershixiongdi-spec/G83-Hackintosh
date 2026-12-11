# macOS单系统装机助手 —— 制作「EFI + 恢复镜像」二合一 U 盘，用于整盘只装 macOS（不保留 Windows）
# 需以管理员身份运行（会自己提权），文件保存为 UTF-8 with BOM
param([switch]$Elevated)

$ErrorActionPreference = 'Continue'

$script:Version   = '1.0.0'
$script:BuildDate = '2026-12-11'
$script:AppName   = 'macOS单系统装机助手'

$script:BoardId     = 'Mac-937A206F2EE63C01'
$script:Mlb         = '00000000000000000'
$script:MinDmgBytes = 700MB
$script:MinUsbGB    = 8
$script:EfiPartMB   = 300
$script:RecPartMB   = 2048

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
$script:EfiDir   = $null
$script:UsbList  = @()
$script:Busy     = $false

# ---------------------------------------------------------------- 工具函数
function Get-SearchDirs {
    $list = New-Object System.Collections.ArrayList
    if ($PSScriptRoot) { [void]$list.Add($PSScriptRoot) }
    [void]$list.Add([Environment]::GetFolderPath('Desktop'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'Desktop'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'Downloads'))
    [void]$list.Add((Join-Path $env:USERPROFILE 'OpenCoreDeploy'))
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

# 找一个含 OC\OpenCore.efi 的目录，返回它作为 EFI 的根
function Test-EfiRoot([string]$path) {
    if (-not $path) { return $false }
    $oc = Join-Path $path 'OC\OpenCore.efi'
    if (-not (Test-Path -LiteralPath $oc)) { $oc = Join-Path $path 'EFI\OC\OpenCore.efi' }
    return (Test-Path -LiteralPath $oc)
}

function Find-EfiSource {
    foreach ($root in (Get-SearchDirs)) {
        foreach ($cand in @($root, (Join-Path $root 'EFI'))) {
            if (Test-EfiRoot $cand) { return $cand }
        }
        $hits = Get-ChildItem -LiteralPath $root -Recurse -Filter 'OpenCore.efi' -File -ErrorAction SilentlyContinue -Depth 4
        foreach ($h in $hits) {
            $ocDir = $h.DirectoryName
            if ((Split-Path $ocDir -Leaf) -ne 'OC') { continue }
            $parent = Split-Path $ocDir -Parent
            if ((Split-Path $parent -Leaf) -eq 'EFI') { return $parent }
            return $parent
        }
    }
    return $null
}

function Get-ConfigTriple([string]$efiRoot) {
    $p = Join-Path $efiRoot 'OC\config.plist'
    if (-not (Test-Path -LiteralPath $p)) { $p = Join-Path $efiRoot 'EFI\OC\config.plist' }
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $t = [System.IO.File]::ReadAllText($p)
    $get = {
        param($key)
        # ROM 在 config.plist 里是 <data>，其余是 <string>
        $m = [regex]::Match($t, '<key>' + [regex]::Escape($key) + '</key>\s*<(?:string|data)>\s*([^<]*?)\s*</(?:string|data)>')
        if ($m.Success) { return $m.Groups[1].Value.Trim() } else { return '' }
    }
    return [pscustomobject]@{
        Path = $p
        Sn   = (& $get 'SystemSerialNumber')
        Mlb  = (& $get 'MLB')
        Uuid = (& $get 'SystemUUID')
        Rom  = (& $get 'ROM')
    }
}

function Get-UsbDisks {
    $res = @()
    foreach ($d in (Get-Disk | Where-Object { $_.BusType -eq 'USB' })) {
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
        $null = $br.ReadByte(); $null = $br.ReadByte(); $null = $br.ReadByte(); $null = $br.ReadByte()
        $chunkCount = [int64]$br.ReadUInt64()
        $null = $br.ReadUInt64(); $null = $br.ReadUInt64()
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
        return @{ Ok = $false
                  Log = ('磁盘 ' + $disk.Number + ' 的总线类型是 ' + $disk.BusType + '，不是 USB，拒绝写入')
                  Msg = '该设备不是 USB 移动盘，工具拒绝对其操作。请插入 U 盘后点「刷新」。'
                  Title = '已阻止' }
    }
    if ($disk.IsBoot -or $disk.IsSystem) {
        return @{ Ok = $false
                  Log = '该设备是系统/引导盘，拒绝写入'
                  Msg = '该设备被识别为系统盘或引导盘，绝对不允许格式化。'
                  Title = '已阻止' }
    }
    if ($disk.Size -lt ($script:MinUsbGB * 1GB)) {
        $gb = [math]::Round($disk.Size/1GB, 2)
        return @{ Ok = $false
                  Log = ('U 盘只有 ' + $gb + ' GB，小于 ' + $script:MinUsbGB + ' GB，容量不足')
                  Msg = ('这个 U 盘只有 ' + $gb + ' GB，小于 ' + $script:MinUsbGB + ' GB。' + "`r`n`r`n" +
                         '二合一启动盘要同时放 OpenCore EFI（约 51 MB）和恢复镜像（884 MB），加上 EFI 分区与簇开销，至少要 8 GB。' + "`r`n`r`n" +
                         '请换一个 8 GB 以上的 U 盘（建议 16 GB 及以上）。')
                  Title = '容量不足' }
    }
    return @{ Ok = $true }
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

function Get-FreeLetter {
    $used = @()
    foreach ($v in (Get-Volume -ErrorAction SilentlyContinue)) { if ($v.DriveLetter) { $used += [string]$v.DriveLetter } }
    foreach ($c in 'S','R','Q','P','O','N','M','L','K') {
        if ($used -notcontains $c) { return $c }
    }
    throw '没有空闲盘符可分配'
}

# ---------------------------------------------------------------- 窗体
$form = New-Object System.Windows.Forms.Form
$form.Text = $script:AppName + ' v' + $script:Version + ' — 单盘只装 macOS · 二合一启动盘'
$form.Size = New-Object System.Drawing.Size(920, 900)
$form.StartPosition = 'CenterScreen'
$form.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$title = New-Object System.Windows.Forms.Label
$title.Text = $script:AppName
$title.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 16, [System.Drawing.FontStyle]::Bold)
$title.ForeColor = [System.Drawing.Color]::FromArgb(30, 41, 59)
$title.Location = New-Object System.Drawing.Point(18, 12)
$title.Size = New-Object System.Drawing.Size(330, 32)
$form.Controls.Add($title)

$verLabel = New-Object System.Windows.Forms.Label
$verLabel.Text = 'v' + $script:Version
$verLabel.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$verLabel.ForeColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$verLabel.Location = New-Object System.Drawing.Point(250, 20)
$verLabel.AutoSize = $true
$form.Controls.Add($verLabel)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = '一台机器、一块硬盘、只装 macOS：U 盘分两个区，ESP 放 OpenCore，另一个区放恢复镜像，插上就能装'
$sub.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$sub.Location = New-Object System.Drawing.Point(20, 46)
$sub.Size = New-Object System.Drawing.Size(870, 20)
$form.Controls.Add($sub)

# ---------------------------------------------------------------- EFI 区
$efiBox = New-Object System.Windows.Forms.GroupBox
$efiBox.Text = '① OpenCore EFI（引导文件）'
$efiBox.Location = New-Object System.Drawing.Point(18, 72)
$efiBox.Size = New-Object System.Drawing.Size(866, 104)
$efiBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($efiBox)

$efiState = New-Object System.Windows.Forms.Label
$efiState.Location = New-Object System.Drawing.Point(12, 22)
$efiState.Size = New-Object System.Drawing.Size(840, 20)
$efiState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$efiBox.Controls.Add($efiState)

$efiDetail = New-Object System.Windows.Forms.Label
$efiDetail.Location = New-Object System.Drawing.Point(12, 46)
$efiDetail.Size = New-Object System.Drawing.Size(840, 20)
$efiDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$efiDetail.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$efiBox.Controls.Add($efiDetail)

$efiScan = New-Object System.Windows.Forms.Button
$efiScan.Text = '重新扫描'
$efiScan.Location = New-Object System.Drawing.Point(12, 70)
$efiScan.Size = New-Object System.Drawing.Size(96, 28)
$efiScan.FlatStyle = 'Flat'
$efiBox.Controls.Add($efiScan)

$efiPick = New-Object System.Windows.Forms.Button
$efiPick.Text = '选择 EFI 文件夹…'
$efiPick.Location = New-Object System.Drawing.Point(116, 70)
$efiPick.Size = New-Object System.Drawing.Size(150, 28)
$efiPick.FlatStyle = 'Flat'
$efiBox.Controls.Add($efiPick)

$efiSite = New-Object System.Windows.Forms.Button
$efiSite.Text = '打开发布页'
$efiSite.Location = New-Object System.Drawing.Point(274, 70)
$efiSite.Size = New-Object System.Drawing.Size(110, 28)
$efiSite.FlatStyle = 'Flat'
$efiBox.Controls.Add($efiSite)

$efiNote = New-Object System.Windows.Forms.Label
$efiNote.Text = '没有 EFI 时，先用「OpenCore部署助手」的①下载并解压，它会解到 %USERPROFILE%\OpenCoreDeploy'
$efiNote.Location = New-Object System.Drawing.Point(396, 74)
$efiNote.Size = New-Object System.Drawing.Size(456, 32)
$efiNote.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$efiNote.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$efiBox.Controls.Add($efiNote)

# ---------------------------------------------------------------- 镜像区
$imgBox = New-Object System.Windows.Forms.GroupBox
$imgBox.Text = '② 恢复镜像（BaseSystem.dmg + BaseSystem.chunklist）'
$imgBox.Location = New-Object System.Drawing.Point(18, 184)
$imgBox.Size = New-Object System.Drawing.Size(866, 104)
$imgBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($imgBox)

$imgState = New-Object System.Windows.Forms.Label
$imgState.Location = New-Object System.Drawing.Point(12, 22)
$imgState.Size = New-Object System.Drawing.Size(840, 20)
$imgState.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 10, [System.Drawing.FontStyle]::Bold)
$imgBox.Controls.Add($imgState)

$imgDetail = New-Object System.Windows.Forms.Label
$imgDetail.Location = New-Object System.Drawing.Point(12, 46)
$imgDetail.Size = New-Object System.Drawing.Size(840, 20)
$imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$imgDetail.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$imgBox.Controls.Add($imgDetail)

$scanBtn = New-Object System.Windows.Forms.Button
$scanBtn.Text = '重新扫描'
$scanBtn.Location = New-Object System.Drawing.Point(12, 70)
$scanBtn.Size = New-Object System.Drawing.Size(96, 28)
$scanBtn.FlatStyle = 'Flat'
$imgBox.Controls.Add($scanBtn)

$pickBtn = New-Object System.Windows.Forms.Button
$pickBtn.Text = '选择文件'
$pickBtn.Location = New-Object System.Drawing.Point(116, 70)
$pickBtn.Size = New-Object System.Drawing.Size(96, 28)
$pickBtn.FlatStyle = 'Flat'
$imgBox.Controls.Add($pickBtn)

$dlBtn = New-Object System.Windows.Forms.Button
$dlBtn.Text = '自动下载（约 843 MB）'
$dlBtn.Location = New-Object System.Drawing.Point(220, 70)
$dlBtn.Size = New-Object System.Drawing.Size(190, 28)
$dlBtn.FlatStyle = 'Flat'
$dlBtn.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$dlBtn.ForeColor = [System.Drawing.Color]::White
$imgBox.Controls.Add($dlBtn)

$imgNote = New-Object System.Windows.Forms.Label
$imgNote.Text = '直接抓苹果官方恢复镜像，不依赖 Python；也可把文件放到桌面让它自动认'
$imgNote.Location = New-Object System.Drawing.Point(420, 74)
$imgNote.Size = New-Object System.Drawing.Size(430, 32)
$imgNote.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$imgNote.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$imgBox.Controls.Add($imgNote)

# ---------------------------------------------------------------- U 盘区
$usbBox = New-Object System.Windows.Forms.GroupBox
$usbBox.Text = '③ 目标 U 盘（仅 USB 移动盘，≥ 8 GB，会被分成三个区）'
$usbBox.Location = New-Object System.Drawing.Point(18, 296)
$usbBox.Size = New-Object System.Drawing.Size(866, 96)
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
$usbWarn.Text = '⚠ 制作会重建分区表并清空整个 U 盘，请确认盘内没有需要保留的文件'
$usbWarn.Location = New-Object System.Drawing.Point(12, 52)
$usbWarn.Size = New-Object System.Drawing.Size(840, 20)
$usbWarn.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
$usbWarn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$usbBox.Controls.Add($usbWarn)

$usbNote = New-Object System.Windows.Forms.Label
$usbNote.Text = '分区方案：EFI 300 MB（FAT32，放 OpenCore）｜OCRECOVERY 2 GB（FAT32，放恢复镜像）｜余下空间 USB-DATA（exFAT，可正常存文件）'
$usbNote.Location = New-Object System.Drawing.Point(12, 72)
$usbNote.Size = New-Object System.Drawing.Size(840, 18)
$usbNote.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$usbNote.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$usbBox.Controls.Add($usbNote)

# ---------------------------------------------------------------- 制作区
$goBtn = New-Object System.Windows.Forms.Button
$goBtn.Text = '一键制作单系统启动盘'
$goBtn.Location = New-Object System.Drawing.Point(18, 400)
$goBtn.Size = New-Object System.Drawing.Size(866, 46)
$goBtn.FlatStyle = 'Flat'
$goBtn.BackColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
$goBtn.ForeColor = [System.Drawing.Color]::White
$goBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($goBtn)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(18, 452)
$bar.Size = New-Object System.Drawing.Size(866, 18)
$bar.Minimum = 0
$bar.Maximum = 100
$form.Controls.Add($bar)

$stateLbl = New-Object System.Windows.Forms.Label
$stateLbl.Text = '待机'
$stateLbl.Location = New-Object System.Drawing.Point(20, 474)
$stateLbl.Size = New-Object System.Drawing.Size(860, 20)
$stateLbl.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$form.Controls.Add($stateLbl)

# ---------------------------------------------------------------- 日志
$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(18, 502)
$logBox.Size = New-Object System.Drawing.Size(866, 286)
$logBox.Multiline = $true
$logBox.ScrollBars = 'Vertical'
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(203, 213, 225)
$logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$form.Controls.Add($logBox)

$docBtn = New-Object System.Windows.Forms.Button
$docBtn.Text = '技术说明'
$docBtn.Location = New-Object System.Drawing.Point(596, 800)
$docBtn.Size = New-Object System.Drawing.Size(88, 30)
$docBtn.FlatStyle = 'Flat'
$form.Controls.Add($docBtn)

$guideBtn = New-Object System.Windows.Forms.Button
$guideBtn.Text = '单系统步骤'
$guideBtn.Location = New-Object System.Drawing.Point(690, 800)
$guideBtn.Size = New-Object System.Drawing.Size(100, 30)
$guideBtn.FlatStyle = 'Flat'
$guideBtn.BackColor = [System.Drawing.Color]::FromArgb(37, 99, 235)
$guideBtn.ForeColor = [System.Drawing.Color]::White
$guideBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($guideBtn)

$exitBtn = New-Object System.Windows.Forms.Button
$exitBtn.Text = '退出'
$exitBtn.Location = New-Object System.Drawing.Point(796, 800)
$exitBtn.Size = New-Object System.Drawing.Size(88, 30)
$exitBtn.FlatStyle = 'Flat'
$form.Controls.Add($exitBtn)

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
        $imgDetail.Text = ('BaseSystem.dmg  ({0} MB)  目录：{1}' -f $mb, $img.Dir)
        $imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    } else {
        $script:ImageDir = $null
        $imgState.Text = '✘ 未找到恢复镜像'
        $imgState.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
        $imgDetail.Text = '需要 BaseSystem.dmg（>700 MB）+ BaseSystem.chunklist，放桌面或点「自动下载」'
        $imgDetail.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
    }
}

function Update-Efi {
    $efi = Find-EfiSource
    if ($efi) {
        $script:EfiDir = $efi
        $oc = Join-Path $efi 'OC\OpenCore.efi'
        if (-not (Test-Path -LiteralPath $oc)) { $oc = Join-Path $efi 'EFI\OC\OpenCore.efi' }
        $mb = [math]::Round((Get-Item -LiteralPath $oc).Length/1MB, 2)
        $efiState.Text = '✔ 已就绪'
        $efiState.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
        $tri = Get-ConfigTriple $efi
        $triTxt = '三码：读不到 config.plist'
        if ($tri) {
            if ($tri.Sn -and $tri.Mlb -and $tri.Uuid -and $tri.Rom) {
                $triTxt = ('三码：已填（SN ' + $tri.Sn + '）')
            } else {
                $triTxt = '三码：⚠ 有空项（iCloud / App Store 会异常）'
            }
        }
        $efiDetail.Text = ('OpenCore.efi {0} MB  目录：{1}   {2}' -f $mb, $efi, $triTxt)
        $efiDetail.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
    } else {
        $script:EfiDir = $null
        $efiState.Text = '✘ 未找到 OpenCore EFI'
        $efiState.ForeColor = [System.Drawing.Color]::FromArgb(220, 38, 38)
        $efiDetail.Text = '需要含 OC\OpenCore.efi 的目录，放在桌面或 %USERPROFILE%\OpenCoreDeploy，也可手动选'
        $efiDetail.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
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
        $usbWarn.Text = '⚠ 制作会重建分区表并清空整个 U 盘，请确认盘内没有需要保留的文件'
        $usbWarn.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
    }
}

# ---------------------------------------------------------------- 制作流程
function Invoke-Build {
    if ($script:Busy) { return }
    if (-not $script:EfiDir) { [void][System.Windows.Forms.MessageBox]::Show('还没有找到 OpenCore EFI。请点「选择 EFI 文件夹…」指定。', '缺少 EFI', 'OK', 'Warning'); return }
    if (-not $script:ImageDir) { [void][System.Windows.Forms.MessageBox]::Show('还没有找到恢复镜像。请点「自动下载」或手动放到桌面。', '缺少镜像', 'OK', 'Warning'); return }
    if ($script:UsbList.Count -eq 0) { [void][System.Windows.Forms.MessageBox]::Show('没有检测到 U 盘。', '缺少 U 盘', 'OK', 'Warning'); return }

    $u = $script:UsbList[$usbCombo.SelectedIndex]

    $live = Get-Disk -Number $u.DiskNumber -ErrorAction SilentlyContinue
    $chk = Test-UsbTarget $live
    if (-not $chk.Ok) {
        Write-Log ('【已阻止】' + $chk.Log)
        [void][System.Windows.Forms.MessageBox]::Show($chk.Msg, $chk.Title, 'OK', 'Error')
        return
    }

    $tri = Get-ConfigTriple $script:EfiDir
    $triWarn = ''
    if ($tri -and -not ($tri.Sn -and $tri.Mlb -and $tri.Uuid -and $tri.Rom)) {
        $triWarn = "`r`n`r`n⚠ 这个 EFI 的三码有空项，装好后 iCloud / App Store 会异常。建议先回「OpenCore部署助手」第③步生成三码。"
    }

    $target = $(if ($u.HasLetter) { $u.Letter + ':' } else { '磁盘' + $u.DiskNumber + '（无盘符）' })
    $msg = ('即将重建 {0} 的分区表（{1} GB）：' + "`r`n`r`n" +
            '  EFI 300 MB（FAT32）← OpenCore' + "`r`n" +
            '  OCRECOVERY 2 GB（FAT32）← 恢复镜像' + "`r`n" +
            '  USB-DATA 剩余空间（exFAT）' + "`r`n`r`n" +
            'U 盘上的所有数据都会被清空。确认继续吗？' + $triWarn) -f $target, $u.SizeGB
    if ([System.Windows.Forms.MessageBox]::Show($msg, '确认制作', 'YesNo', 'Warning') -ne 'Yes') { Write-Log '已取消'; return }

    $script:Busy = $true
    $goBtn.Enabled = $false
    $espLetter = $null
    $recLetter = $null
    try {
        Set-Bar 2
        Write-Log ('开始制作 → ' + $target + '（USB 磁盘 ' + $u.DiskNumber + '）')

        # ---- ① 重建分区表（diskpart 最稳，能直接建 EFI 分区）----
        Write-Log '① 重建分区表：GPT + EFI 300MB + OCRECOVERY 2GB + 剩余数据区'
        $sL = Get-FreeLetter
        $usedAfterS = @()
        foreach ($v in (Get-Volume -ErrorAction SilentlyContinue)) { if ($v.DriveLetter) { $usedAfterS += [string]$v.DriveLetter } }
        $rL = $null
        foreach ($c in 'R','Q','P','O','N','M','L','K') {
            if ($usedAfterS -notcontains $c -and $c -ne $sL) { $rL = $c; break }
        }
        if (-not $rL) { throw '没有第二个空闲盘符可分配' }

        $dp = @(
            ('select disk ' + $u.DiskNumber),
            'clean',
            'convert gpt',
            ('create partition efi size=' + $script:EfiPartMB),
            'format quick fs=fat32 label="EFI"',
            ('assign letter=' + $sL),
            ('create partition primary size=' + $script:RecPartMB),
            'format quick fs=fat32 label="OCRECOVERY"',
            ('assign letter=' + $rL),
            'create partition primary',
            'format quick fs=exfat label="USB-DATA"',
            'assign'
        )
        $dpFile = Join-Path $env:TEMP ('mk_single_' + [guid]::NewGuid().ToString('N') + '.txt')
        [System.IO.File]::WriteAllLines($dpFile, $dp, [System.Text.Encoding]::ASCII)
        Write-Log ('   diskpart /s ' + $dpFile)
        $out = & diskpart.exe /s $dpFile 2>&1
        Remove-Item -LiteralPath $dpFile -Force -ErrorAction SilentlyContinue
        if ($LASTEXITCODE -ne 0) { throw ('diskpart 返回 ' + $LASTEXITCODE + "`r`n" + ($out -join "`r`n")) }
        Write-Log ('   完成，EFI = ' + $sL + ':，恢复区 = ' + $rL + ':')
        $espLetter = $sL
        $recLetter = $rL
        Start-Sleep -Milliseconds 1200
        Set-Bar 12

        # ---- ② 拷贝 EFI ----
        Write-Log ('② 拷贝 OpenCore 到 EFI 分区 ' + $espLetter + ':\EFI')
        $espDst = $espLetter + ':\EFI'
        New-Item -ItemType Directory -Force -Path $espDst | Out-Null
        $srcEfi = $script:EfiDir
        if ((Split-Path $srcEfi -Leaf) -eq 'EFI') {
            Copy-Item -Path (Join-Path $srcEfi '*') -Destination $espDst -Recurse -Force
        } else {
            Copy-Item -Path (Join-Path $srcEfi '*') -Destination $espDst -Recurse -Force
        }
        $ocFile = Join-Path $espDst 'OC\OpenCore.efi'
        if (-not (Test-Path -LiteralPath $ocFile)) { throw '拷贝后找不到 \EFI\OC\OpenCore.efi，EFI 目录结构不对' }
        Write-Log ('   OpenCore.efi 已就位（' + [math]::Round((Get-Item -LiteralPath $ocFile).Length/1MB,2) + ' MB）')
        $bootFile = Join-Path $espDst 'BOOT\BOOTx64.efi'
        if (Test-Path -LiteralPath $bootFile) {
            Write-Log '   BOOT\BOOTx64.efi 已就位'
        } else {
            Write-Log '   ⚠ 缺 BOOT\BOOTx64.efi，部分主板会找不到启动项，请确认 EFI 包完整'
        }
        Set-Bar 28

        # ---- ③ 拷贝恢复镜像 ----
        Write-Log ('③ 拷贝恢复镜像到 ' + $recLetter + ':\com.apple.recovery.boot')
        $recDst = $recLetter + ':\com.apple.recovery.boot'
        New-Item -ItemType Directory -Force -Path $recDst | Out-Null
        Copy-Item -LiteralPath $script:ImageDir.Chunk -Destination $recDst -Force
        Set-Bar 31

        $srcDmg = $script:ImageDir.Dmg
        $total = (Get-Item -LiteralPath $srcDmg).Length
        $inS = [System.IO.File]::OpenRead($srcDmg)
        $outS = [System.IO.File]::Create((Join-Path $recDst 'BaseSystem.dmg'))
        $buf = New-Object byte[] (4MB)
        $done = 0L
        $lastPct = 0
        while (($n = $inS.Read($buf, 0, $buf.Length)) -gt 0) {
            $outS.Write($buf, 0, $n)
            $done += $n
            $pct = 31 + [int](58 * $done / $total)
            if ($pct -ne $lastPct) { Set-Bar $pct; $lastPct = $pct }
        }
        $outS.Close(); $inS.Close()
        Write-Log ('   完成，' + [math]::Round($done/1MB,1) + ' MB')
        Set-Bar 90

        # ---- ④ 校验 ----
        Write-Log '④ 校验'
        $a = (Get-FileHash -LiteralPath $srcDmg -Algorithm SHA256).Hash
        $b = (Get-FileHash -LiteralPath (Join-Path $recDst 'BaseSystem.dmg') -Algorithm SHA256).Hash
        if ($a -ne $b) { throw '恢复镜像拷贝后 SHA256 不一致' }
        Write-Log '   BaseSystem.dmg SHA256 一致'
        $ck = Test-Chunklist $srcDmg $script:ImageDir.Chunk
        if ($ck.Ok) { Write-Log ('   ' + $ck.Msg) } else { Write-Log ('   ⚠ ' + $ck.Msg) }
        Write-Log ('   EFI 分区内容：' + ((Get-ChildItem -LiteralPath $espDst -Directory | Select-Object -ExpandProperty Name) -join ' / '))

        Set-Bar 100
        Write-Log '===== 启动盘制作完成 ====='
        Write-Log ('EFI 分区  ' + $espLetter + ':\EFI\OC\OpenCore.efi')
        Write-Log ('恢复镜像  ' + $recLetter + ':\com.apple.recovery.boot\BaseSystem.dmg')
        Write-Log '下一步：把 U 盘插到目标机 → 开机按 F12 → 选 UEFI 开头的 U 盘项 → OpenCore 里选 macOS Base System'
        [void][System.Windows.Forms.MessageBox]::Show(
            ('制作完成。' + "`r`n`r`n" +
             '这块 U 盘现在自带 OpenCore，目标机不需要有 Windows、不需要动任何现有分区。' + "`r`n`r`n" +
             '装机时在磁盘工具里选整块内置硬盘「抹掉」，macOS 会自己建 EFI 分区。' + "`r`n`r`n" +
             '装完第一次进桌面后，务必运行 macOS 侧的「macOS单系统收尾」把 OpenCore 写进内置盘，否则拔掉 U 盘就开不了机。'),
            '完成', 'OK', 'Information')
    } catch {
        Write-Log ('【失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '制作失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $goBtn.Enabled = $true
        Update-Usb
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
        [void][System.Windows.Forms.MessageBox]::Show('下载完成，镜像已就绪，可以点「一键制作单系统启动盘」了。', '下载完成', 'OK', 'Information')
    } catch {
        Write-Log ('【下载失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '下载失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $dlBtn.Enabled = $true
    }
}

# ---------------------------------------------------------------- 单系统步骤
$script:GuideText = @'
单盘只装 macOS · 全程八步

━━━ 开始前，先认清和双系统的四点差别 ━━━

  1) 不用压缩 C 盘，也不用留 120 GB 未分配 —— 整块硬盘都归 macOS
  2) 不用抢启动项 —— 没有 Windows 会把自己排回第一位
  3) 不用改 RealTimeIsUniversal —— 没有 Windows 就不会有 8 小时时差
  4) 这台机器上的数据会被全部抹掉，装之前必须把要留的东西拷到别的盘

  如果这台机器现在装着 Windows，而且里面的东西还要留：
  先备份，再往下走。抹盘之后没有回收站。

━━━ 第 1 步：在另一台 Windows 电脑上做启动盘 ━━━

  目标机马上要被抹掉，所以做盘这件事最好放在另一台机器上做；也可以趁现在这台
  还能开机时先做好 U 盘，再抹盘。

  1) 准备一个 8 GB 以上 U 盘（建议 16 GB），插上
  2) 双击「启动macOS单系统盘.cmd」
  3) 先确认 ① EFI 已就绪（三码那行应为「已填」）
     没有 EFI 就先跑一遍 OpenCore部署助手 的第①步，把 EFI 解到 OpenCoreDeploy
  4) 确认 ② 恢复镜像已就绪；没有就点「自动下载（约 843 MB）」
  5) 在 ③ 里选中这块 U 盘 → 点「一键制作单系统启动盘」→ 确认

  成品 U 盘是三个分区：
     EFI 300 MB       FAT32   OpenCore 引导
     OCRECOVERY 2 GB  FAT32   恢复镜像
     USB-DATA 剩余     exFAT   平时还能存文件

━━━ 第 2 步：进 BIOS 调三项 ━━━

  dynabook G83/HU（i5-1145G7）开机按 F2 进 BIOS：

   - Secure Boot         → Disabled（必须关，否则 OpenCore 起不来）
   - Boot Mode           → UEFI（不要 Legacy / CSM）
   - SATA / NVMe 模式    → AHCI

  保存退出（F10）。

━━━ 第 3 步：从 U 盘启动 ━━━

  关机，插上 U 盘，开机连按 F12，进 Boot Menu。
  选带 UEFI: 前缀的那一项（你的 U 盘名），不要选没有 UEFI 的 Legacy 项。

  进 OpenCore 选单后，选「macOS Base System」。这就是恢复环境。

━━━ 第 4 步：整盘抹掉（单系统最关键的一步）━━━

  打开「磁盘工具」→ 菜单栏「显示」→「显示所有设备」。
  这一步必须做，否则看不到整块硬盘，只看到一个卷。

  然后：
   1) 选最上面那块内置硬盘（约 238 GB，不是 U 盘）
   2) 点「抹掉」（不是「分区」）
   3) 名称填 Macintosh HD
   4) 格式选 APFS
   5) 方案选 GUID 分区图
   6) 抹掉

  抹掉会把这块盘上的一切清空：Windows、Recovery 分区、原有 EFI，全都没了。
  这正是单系统要的结果。

  ⚠ 只抹内置硬盘，别抹 U 盘 —— U 盘抹了就没引导也没镜像了。

━━━ 第 5 步：安装 ━━━

  退出磁盘工具 → 回恢复环境主界面 →「安装 macOS Sequoia」→ 同意协议
  → 目标盘选刚抹出来的 Macintosh HD → 开始。

  装到一半会重启 2~3 次。每次都还要按 F12 选 U 盘，再在 OpenCore 里选
  macOS Installer 或新出现的那个 macOS 卷，让它接着装。

  这一步 U 盘不能拔：内置盘的 EFI 分区是空的，只有 U 盘能引导。

━━━ 第 6 步：首次配置 ━━━

  选语言、连 Wi-Fi（Intel 无线网卡驱动生效时可用）、建账号。
  进到桌面，系统就装好了 —— 但这时拔掉 U 盘还是开不了机。

━━━ 第 7 步：把 OpenCore 写进内置盘（必做）━━━

  把 U 盘上那两个 macOS 侧脚本拷到桌面（U 盘 USB-DATA 区里就有），然后：

      chmod +x ~/Desktop/macOS单系统收尾.command
      chmod +x ~/Desktop/macOS单系统收尾.sh
      双击 macOS单系统收尾.command

  菜单里选 3「把 EFI 写入内置盘」，它会：
   - 找到内置盘的 EFI 分区（约 200 MB）并挂载
   - 把现有 EFI 备份到桌面
   - 把 U 盘里的 OpenCore 完整拷进去
   - 校验 OC/OpenCore.efi、BOOT/BOOTx64.efi 都在
   - 用 bless 把这块盘设为启动盘

  做完拔掉 U 盘，重启，能自己进 OpenCore 就算成功。

  如果重启直接进 Windows 或黑屏：进 BIOS 的 Boot 顺序，把
  「UEFI OS」或「OpenCore」调到第一位。

━━━ 第 8 步：装显卡驱动包（必做）━━━

  不装这两个包，桌面会纯白、鼠标卡顿、显卡没有加速，
  system_profiler SPDisplaysDataType 会显示 No Kext Loaded、VRAM 只有 7 MB。

   1) 安装 WhateverXe-Graphics-0.4.6.pkg，重启
   2) 安装 TGLDmic-HAL-startup-fix.pkg，重启

  装好后应该显示：Intel Iris Xe Graphics、VRAM 1536 MB、Metal 2。

  剩下的检查（kext 加载、Wi-Fi 蓝牙音频电池、生成诊断报告）
  都在 macOS单系统收尾 的菜单里，逐项跑一遍就行。

━━━ 单系统专属提醒 ━━━

  · 时间不用改注册表，直接在「系统设置 → 通用 → 日期与时间」里选时区即可
  · 以后想装 Windows，必须在 macOS 里用「启动转换助理」或在磁盘工具里再切一块
    空间出来，别直接拿 Windows 安装盘去装 —— 它会把 OpenCore 的启动项挤掉
  · U 盘别急着格式化：EFI 分区里那份 OpenCore 是唯一的备份，
    等内置盘能独立启动、并且把 EFI 备份到桌面之后再说
'@

$script:DocText = @'
本工具的每一步，等价于下面这些手工命令。

━━━ 一、U 盘分区方案 ━━━

三个分区，为什么这么分：

  EFI 300 MB FAT32       OpenCore 只认 FAT32，且必须叫 EFI 类型分区
  OCRECOVERY 2 GB FAT32  恢复镜像固定读 com.apple.recovery.boot\BaseSystem.dmg
  USB-DATA 剩余 exFAT    Windows 自带格式化不支持 >32 GB 的 FAT32，
                         所以余下空间单独给 exFAT，平时还能当普通 U 盘用

diskpart 等价命令（管理员 CMD）：

  diskpart
  list disk
  select disk 1                 ← 换成你的 U 盘编号，看容量别选错
  clean
  convert gpt
  create partition efi size=300
  format quick fs=fat32 label="EFI"
  assign letter=S
  create partition primary size=2048
  format quick fs=fat32 label="OCRECOVERY"
  assign letter=R
  create partition primary
  format quick fs=exfat label="USB-DATA"
  assign
  exit

━━━ 二、EFI 放哪里 ━━━

  S:\EFI\BOOT\BOOTx64.efi
  S:\EFI\OC\OpenCore.efi
  S:\EFI\OC\config.plist
  S:\EFI\OC\Kexts\...
  S:\EFI\OC\Drivers\...

拷贝命令：

  robocopy "C:\Users\你\OpenCoreDeploy\EFI" S:\EFI /E

BOOTx64.efi 是 OpenCorePkg 里的引导器，不是 OpenCore.efi 改个名。
少了它，部分主板扫不到启动项。

━━━ 三、恢复镜像放哪里 ━━━

  R:\com.apple.recovery.boot\BaseSystem.dmg
  R:\com.apple.recovery.boot\BaseSystem.chunklist

  copy "C:\Users\你\Desktop\com.apple.recovery.boot\BaseSystem.dmg"       R:\com.apple.recovery.boot\
  copy "C:\Users\你\Desktop\com.apple.recovery.boot\BaseSystem.chunklist" R:\com.apple.recovery.boot\

目录名一个字都不能改，OpenCore 是按固定路径找的。

━━━ 四、校验 ━━━

  Get-FileHash R:\com.apple.recovery.boot\BaseSystem.dmg -Algorithm SHA256

和源文件哈希比，一致才算拷完整。本工具还会额外跑一遍 chunklist 分块校验
（BaseSystem.chunklist 是苹果给的分块 SHA256 清单，共 85 块）。

━━━ 五、镜像怎么来的 ━━━

本工具内置了苹果官方恢复接口，不依赖 Python。等价于 OpenCorePkg 自带的 macrecovery：

  cd OpenCorePkg\Utilities\macrecovery
  python macrecovery.py -b Mac-937A206F2EE63C01 -m 00000000000000000 -o com.apple.recovery.boot -n BaseSystem download

  -b  board-id，Mac-937A206F2EE63C01 对应 Sequoia 15.8
  -m  匿名型号值，固定 00000000000000000
  -o  输出目录
  -n  文件名前缀

末尾出现 Image verification complete! 才算成功。

━━━ 六、为什么不能拿 Rufus / Etcher / UltraISO ━━━

它们只认 ISO / IMG 这类整盘镜像，而 BaseSystem.dmg 是苹果的磁盘映像，
不是可写入的整盘镜像，写进去也起不来。恢复环境必须靠 OpenCore 去读
FAT32 分区上的 .dmg，这是苹果自家恢复机制的固定姿势。

━━━ 七、单系统和双系统的差别 ━━━

  双系统                          单系统
  ─────────────────────────────  ─────────────────────────────
  C 盘压缩出 120 GB 未分配        整盘抹掉，不需要压缩
  ESP 只有 250 MB，镜像另放 U 盘    U 盘自带 EFI 分区放 OpenCore
  装完 Windows 抢启动项            没有 Windows，不存在抢
  时间差 8 小时要改注册表          只设时区即可
  macOS 装在 C 盘后面的空闲区      macOS 独占整块盘

━━━ 八、macOS 侧为什么还要一个工具 ━━━

因为磁盘工具抹盘之后，内置盘上那个新 EFI 分区是空的 ——
OpenCore 只在 U 盘上。装完必须把 EFI 拷进内置盘，否则一拔 U 盘就开不了机。
这一步在 macOS 里做最省事：ESP 分区在 macOS 下用 diskutil 挂载、拷贝、
bless 一条龙，比在 Windows 下折腾 PE 简单得多。

  sudo diskutil mount disk0s1                  ← 挂载内置盘 EFI 分区
  sudo cp -R /Volumes/EFI/EFI /Volumes/EFI_NEW/ ← 或用 rsync -a
  sudo bless --mount /Volumes/EFI_NEW --setBoot --file /Volumes/EFI_NEW/EFI/OC/OpenCore.efi

这套命令已经写进「macOS单系统收尾」，点菜单第 3 项就行。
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

# ---------------------------------------------------------------- 事件绑定
$scanBtn.Add_Click({ Update-Image; Write-Log '已重新扫描镜像' })
$efiScan.Add_Click({ Update-Efi; Write-Log '已重新扫描 EFI' })
$usbRefresh.Add_Click({ Update-Usb; Write-Log ('检测到 ' + $script:UsbList.Count + ' 个 U 盘') })
$goBtn.Add_Click({ Invoke-Build })
$dlBtn.Add_Click({ Invoke-Download })
$exitBtn.Add_Click({ $form.Close() })
$docBtn.Add_Click({
    Show-DocDialog '技术说明 — 每一步对应的命令' $script:DocText 800 720 'Consolas'
})
$guideBtn.Add_Click({
    Show-DocDialog '单系统步骤 — 从做 U 盘到第一次进桌面' $script:GuideText 840 780 'Microsoft YaHei UI'
})

$efiPick.Add_Click({
    $fbd = New-Object System.Windows.Forms.FolderBrowserDialog
    $fbd.Description = '选择 EFI 文件夹（里面要能看到 OC\OpenCore.efi）'
    if ($fbd.ShowDialog() -eq 'OK') {
        $p = $fbd.SelectedPath
        $root = $p
        if (-not (Test-EfiRoot $root)) {
            if (Test-EfiRoot (Join-Path $p 'EFI')) { $root = Join-Path $p 'EFI' }
        }
        if (-not (Test-EfiRoot $root)) {
            [void][System.Windows.Forms.MessageBox]::Show('这个目录里没有 OC\OpenCore.efi，请选 EFI 的上一级目录（里面有 OC 和 BOOT 两个文件夹）。', '不是 EFI 目录', 'OK', 'Warning')
            return
        }
        $script:EfiDir = $root
        $tri = Get-ConfigTriple $root
        $triTxt = '三码：读不到 config.plist'
        if ($tri) {
            if ($tri.Sn -and $tri.Mlb -and $tri.Uuid -and $tri.Rom) { $triTxt = ('三码：已填（SN ' + $tri.Sn + '）') }
            else { $triTxt = '三码：⚠ 有空项，装好后 iCloud 会异常' }
        }
        $efiState.Text = '✔ 已就绪（手动选择）'
        $efiState.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
        $efiDetail.Text = ('目录：{0}   {1}' -f $root, $triTxt)
        Write-Log ('EFI 已选定：' + $root)
    }
})

$efiSite.Add_Click({
    Start-Process 'https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi'
})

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
        Write-Log ('镜像已选定：' + $dir)
    }
})

# ---------------------------------------------------------------- 启动
Update-Efi
Update-Image
Update-Usb
Write-Log ($script:AppName + ' v' + $script:Version + ' 已启动')
Write-Log '流程：① 确认 EFI → ② 确认恢复镜像 → ③ 选 U 盘 → 点「一键制作单系统启动盘」'
if (-not $script:EfiDir) { Write-Log '⚠ 没找到 EFI，点「选择 EFI 文件夹…」或先跑 OpenCore部署助手 第①步' }

[void]$form.ShowDialog()