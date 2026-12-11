# ============================================================
#  macOS系统C盘压缩助手 v1.1.0
#  给 macOS 腾出未分配空间：显示磁盘容量 → 输入 GB → 执行压缩
#  仅操作本机固定磁盘上的 C 盘，不涉及任何 U 盘
# ============================================================

$script:Version   = '1.1.0'
$script:BuildDate = '2026-12-11'
$script:AppName   = 'macOS系统C盘压缩助手'
$script:MinKeepGB = 60      # C 盘至少保留这么多，低于此值不执行
$script:Busy      = $false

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

# ---------------------------------------------------------------- 工具函数
function Get-Info {
    $cPart = Get-Partition -DriveLetter C -ErrorAction Stop
    $diskNo = $cPart.DiskNumber
    $d = Get-Disk -Number $diskNo
    if ($d.BusType -eq 'USB') { throw 'C 盘位于 USB 设备上，本工具拒绝对其操作' }
    $parts = Get-Partition -DiskNumber $diskNo -ErrorAction SilentlyContinue
    $sumParts = ($parts | Measure-Object -Property Size -Sum).Sum
    $sup = Get-PartitionSupportedSize -DriveLetter C
    $v = Get-Volume -DriveLetter C
    return [pscustomobject]@{
        DiskNumber  = $diskNo
        DiskModel   = $d.FriendlyName
        DiskTotalGB = [math]::Round($d.Size/1GB, 2)
        CSizeGB     = [math]::Round($cPart.Size/1GB, 2)
        CFreeGB     = [math]::Round($v.SizeRemaining/1GB, 2)
        CUsedGB     = [math]::Round(($v.Size - $v.SizeRemaining)/1GB, 2)
        CMinGB      = [math]::Round($sup.SizeMin/1GB, 2)
        MaxShrinkGB = [math]::Floor(($cPart.Size - $sup.SizeMin)/1GB)
        UnallocGB   = [math]::Round(($d.Size - $sumParts)/1GB, 2)
        Style       = $d.PartitionStyle
    }
}

function Write-Log([string]$msg) {
    $line = '[' + (Get-Date).ToString('HH:mm:ss') + '] ' + $msg
    $logBox.AppendText($line + "`r`n")
    $logBox.SelectionStart = $logBox.Text.Length
    $logBox.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Set-Bar([int]$pct) {
    if ($pct -lt 0) { $pct = 0 }
    if ($pct -gt 100) { $pct = 100 }
    $bar.Value = $pct
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-Info {
    try {
        $i = Get-Info
        $script:Info = $i
        $diskModel.Text = ('磁盘：' + $i.DiskModel + '（' + $i.Style + '，' + $i.DiskTotalGB + ' GB）')
        $lineC.Text   = ('C 盘：' + $i.CSizeGB + ' GB　已用 ' + $i.CUsedGB + ' GB　可用 ' + $i.CFreeGB + ' GB')
        $lineMax.Text = ('可压缩上限：' + $i.MaxShrinkGB + ' GB　（再往下压会低于系统允许的最小值 ' + $i.CMinGB + ' GB）')
        $lineUn.Text  = ('当前未分配：' + $i.UnallocGB + ' GB')

        $num.Maximum = [decimal]$i.MaxShrinkGB
        if ($num.Value -gt $num.Maximum) { $num.Value = $num.Maximum }

        if ($i.UnallocGB -ge 100) {
            $status.Text = '✔ 空间已就绪，未分配 ' + $i.UnallocGB + ' GB，可以去装 macOS 了'
            $status.ForeColor = [System.Drawing.Color]::FromArgb(22, 163, 74)
            $status.BackColor = [System.Drawing.Color]::FromArgb(240, 253, 244)
            $goBtn.Text = '仍要再压缩一些'
        } else {
            $status.Text = '✘ C 盘尚未压缩，磁盘上没有给 macOS 留空间'
            $status.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
            $status.BackColor = [System.Drawing.Color]::FromArgb(254, 242, 242)
            $goBtn.Text = '开始压缩'
        }
        Update-Preview
        return $true
    } catch {
        $status.Text = '✘ 无法读取磁盘信息：' + $_.Exception.Message
        $status.ForeColor = [System.Drawing.Color]::FromArgb(185, 28, 28)
        return $false
    }
}

function Update-Preview {
    if (-not $script:Info) { return }
    $g = [double]$num.Value
    $after = [math]::Round($script:Info.CSizeGB - $g, 1)
    if ($num.Value -le 0) {
        $preview.Text = '请输入要压缩出的容量'
        return
    }
    $tone = $(if ($after -lt $script:MinKeepGB) { '  ⚠ 压太小，Windows 会不够用' } else { '' })
    $preview.Text = ('压缩后：C 盘 ' + $after + ' GB（已用 ' + $script:Info.CUsedGB + ' GB），未分配 ' + [math]::Round($script:Info.UnallocGB + $g,1) + ' GB 留给 macOS' + $tone)
}

function Do-Shrink([int]$gb) {
    if ($script:Busy) { return }
    if (-not $script:Info) { if (-not (Update-Info)) { return } }
    $i = $script:Info

    if ($gb -lt 10) {
        [void][System.Windows.Forms.MessageBox]::Show('至少压缩 10 GB。', '输入有误', 'OK', 'Warning'); return
    }
    if ($gb -gt $i.MaxShrinkGB) {
        [void][System.Windows.Forms.MessageBox]::Show(('最多只能压出 ' + $i.MaxShrinkGB + ' GB。' + "`r`n`r`n" +
            '想压更多，先在管理员 CMD 里执行 powercfg /h off 关闭休眠，或把虚拟内存挪到别的盘，然后重新检查。'), '超过上限', 'OK', 'Warning')
        return
    }
    $after = [math]::Round($i.CSizeGB - $gb, 1)
    if ($after -lt $script:MinKeepGB) {
        $r = [System.Windows.Forms.MessageBox]::Show(('压缩后 C 盘只剩 ' + $after + ' GB，Windows 系统盘建议保留 60 GB 以上。' + "`r`n`r`n" + '仍要继续吗？'), '容量偏小', 'YesNo', 'Warning')
        if ($r -ne 'Yes') { return }
    }

    $q = ('即将把 C 盘从 ' + $i.CSizeGB + ' GB 压缩到 ' + $after + ' GB，' + "`r`n" + '腾出 ' + $gb + ' GB 未分配空间给 macOS。' + "`r`n`r`n" +
          '这是磁盘分区调整，通常需要几十秒到几分钟。' + "`r`n" + '过程中请不要断电、不要强制关机。' + "`r`n`r`n" + '确认开始吗？')
    if ([System.Windows.Forms.MessageBox]::Show($q, '确认压缩', 'YesNo', 'Warning') -ne 'Yes') { Write-Log '已取消'; return }

    $script:Busy = $true
    $goBtn.Enabled = $false
    $num.Enabled = $false
    try {
        Set-Bar 15
        Write-Log ('开始压缩：目标腾出 ' + $gb + ' GB')
        $c = Get-Partition -DriveLetter C
        $newSize = $c.Size - ($gb * 1GB)
        $sup = Get-PartitionSupportedSize -DriveLetter C
        if ($newSize -lt $sup.SizeMin) {
            throw ('目标大小小于系统允许的最小值 ' + [math]::Round($sup.SizeMin/1GB,1) + ' GB')
        }
        Set-Bar 40
        Write-Log '调用 Resize-Partition，正在调整分区...'
        Resize-Partition -DriveLetter C -Size $newSize -Confirm:$false
        Set-Bar 90
        Write-Log '分区调整完成，重新读取磁盘状态...'
        Start-Sleep -Milliseconds 600
        Update-Info
        Set-Bar 100
        $i2 = $script:Info
        Write-Log ('完成：C 盘 ' + $i2.CSizeGB + ' GB，未分配 ' + $i2.UnallocGB + ' GB')
        Write-Log '下一步：不要给这块空间新建分区，直接重启进 OpenCore 装 macOS'
        [void][System.Windows.Forms.MessageBox]::Show(('压缩成功。' + "`r`n`r`n" +
            'C 盘：' + $i2.CSizeGB + ' GB' + "`r`n" +
            '未分配：' + $i2.UnallocGB + ' GB' + "`r`n`r`n" +
            '请不要在磁盘管理里给这块空间分区，留给 macOS 安装器的磁盘工具。'), '完成', 'OK', 'Information')
    } catch {
        Set-Bar 0
        Write-Log ('【压缩失败】' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, '压缩失败', 'OK', 'Error')
    } finally {
        $script:Busy = $false
        $goBtn.Enabled = $true
        $num.Enabled = $true
    }
}

# ---------------------------------------------------------------- 窗体
$form = New-Object System.Windows.Forms.Form
$form.Text = $script:AppName + ' v' + $script:Version + ' — 给 macOS 腾出未分配空间'
$form.Size = New-Object System.Drawing.Size(780, 700)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.BackColor = [System.Drawing.Color]::FromArgb(248, 249, 251)
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$head = New-Object System.Windows.Forms.Label
$head.Text = '压缩 C 盘 · 给 macOS 腾空间'
$head.Location = New-Object System.Drawing.Point(18, 14)
$head.Size = New-Object System.Drawing.Size(420, 30)
$head.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 15, [System.Drawing.FontStyle]::Bold)
$head.ForeColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$form.Controls.Add($head)

$ver = New-Object System.Windows.Forms.Label
$ver.Text = 'v' + $script:Version
$ver.Location = New-Object System.Drawing.Point(690, 22)
$ver.Size = New-Object System.Drawing.Size(60, 20)
$ver.ForeColor = [System.Drawing.Color]::FromArgb(148, 163, 184)
$form.Controls.Add($ver)

$sub = New-Object System.Windows.Forms.Label
$sub.Text = '只动本机 C 盘，不涉及任何 U 盘｜操作等价于「磁盘管理 → 压缩卷」'
$sub.Location = New-Object System.Drawing.Point(20, 46)
$sub.Size = New-Object System.Drawing.Size(720, 20)
$sub.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$sub.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$form.Controls.Add($sub)

$infoBox = New-Object System.Windows.Forms.GroupBox
$infoBox.Text = '① 磁盘现状'
$infoBox.Location = New-Object System.Drawing.Point(18, 74)
$infoBox.Size = New-Object System.Drawing.Size(730, 128)
$infoBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($infoBox)

$diskModel = New-Object System.Windows.Forms.Label
$diskModel.Location = New-Object System.Drawing.Point(14, 24)
$diskModel.Size = New-Object System.Drawing.Size(700, 22)
$diskModel.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$infoBox.Controls.Add($diskModel)

$lineC = New-Object System.Windows.Forms.Label
$lineC.Location = New-Object System.Drawing.Point(14, 50)
$lineC.Size = New-Object System.Drawing.Size(700, 22)
$lineC.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$infoBox.Controls.Add($lineC)

$lineMax = New-Object System.Windows.Forms.Label
$lineMax.Location = New-Object System.Drawing.Point(14, 76)
$lineMax.Size = New-Object System.Drawing.Size(700, 22)
$lineMax.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$lineMax.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$infoBox.Controls.Add($lineMax)

$lineUn = New-Object System.Windows.Forms.Label
$lineUn.Location = New-Object System.Drawing.Point(14, 100)
$lineUn.Size = New-Object System.Drawing.Size(700, 22)
$lineUn.ForeColor = [System.Drawing.Color]::FromArgb(100, 116, 139)
$lineUn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 8)
$infoBox.Controls.Add($lineUn)

$status = New-Object System.Windows.Forms.Label
$status.Text = '正在检查...'
$status.Location = New-Object System.Drawing.Point(18, 210)
$status.Size = New-Object System.Drawing.Size(730, 46)
$status.TextAlign = 'MiddleCenter'
$status.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$status.BorderStyle = 'FixedSingle'
$form.Controls.Add($status)

$inBox = New-Object System.Windows.Forms.GroupBox
$inBox.Text = '② 要压缩出多少空间'
$inBox.Location = New-Object System.Drawing.Point(18, 266)
$inBox.Size = New-Object System.Drawing.Size(730, 118)
$inBox.BackColor = [System.Drawing.Color]::White
$form.Controls.Add($inBox)

$lbl = New-Object System.Windows.Forms.Label
$lbl.Text = '压缩出'
$lbl.Location = New-Object System.Drawing.Point(14, 30)
$lbl.Size = New-Object System.Drawing.Size(60, 24)
$inBox.Controls.Add($lbl)

$num = New-Object System.Windows.Forms.NumericUpDown
$num.Location = New-Object System.Drawing.Point(76, 28)
$num.Size = New-Object System.Drawing.Size(100, 26)
$num.Minimum = 10
$num.Maximum = 500
$num.Value = 120
$num.TextAlign = 'Center'
$num.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 11, [System.Drawing.FontStyle]::Bold)
$inBox.Controls.Add($num)

$unit = New-Object System.Windows.Forms.Label
$unit.Text = 'GB'
$unit.Location = New-Object System.Drawing.Point(182, 32)
$unit.Size = New-Object System.Drawing.Size(30, 22)
$inBox.Controls.Add($unit)

$quick = @(100, 120, 150, 180)
$qx = 222
foreach ($q in $quick) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = [string]$q
    $b.Location = New-Object System.Drawing.Point($qx, 27)
    $b.Size = New-Object System.Drawing.Size(56, 28)
    $b.FlatStyle = 'Flat'
    $b.Tag = $q
    $b.Add_Click({
        $val = [decimal]$this.Tag
        if ($val -gt $num.Maximum) { $val = $num.Maximum }
        $num.Value = $val
    })
    $inBox.Controls.Add($b)
    $qx += 62
}

$maxBtn = New-Object System.Windows.Forms.Button
$maxBtn.Text = '取最大'
$maxBtn.Location = New-Object System.Drawing.Point($qx, 27)
$maxBtn.Size = New-Object System.Drawing.Size(70, 28)
$maxBtn.FlatStyle = 'Flat'
$maxBtn.Add_Click({ if ($script:Info) { $num.Value = [decimal]$script:Info.MaxShrinkGB } })
$inBox.Controls.Add($maxBtn)

$preview = New-Object System.Windows.Forms.Label
$preview.Location = New-Object System.Drawing.Point(14, 68)
$preview.Size = New-Object System.Drawing.Size(700, 38)
$preview.ForeColor = [System.Drawing.Color]::FromArgb(51, 65, 85)
$inBox.Controls.Add($preview)

$goBtn = New-Object System.Windows.Forms.Button
$goBtn.Text = '开始压缩'
$goBtn.Location = New-Object System.Drawing.Point(18, 394)
$goBtn.Size = New-Object System.Drawing.Size(730, 50)
$goBtn.FlatStyle = 'Flat'
$goBtn.BackColor = [System.Drawing.Color]::FromArgb(217, 119, 6)
$goBtn.ForeColor = [System.Drawing.Color]::White
$goBtn.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 13, [System.Drawing.FontStyle]::Bold)
$form.Controls.Add($goBtn)

$bar = New-Object System.Windows.Forms.ProgressBar
$bar.Location = New-Object System.Drawing.Point(18, 452)
$bar.Size = New-Object System.Drawing.Size(730, 16)
$bar.Minimum = 0
$bar.Maximum = 100
$form.Controls.Add($bar)

$logBox = New-Object System.Windows.Forms.TextBox
$logBox.Location = New-Object System.Drawing.Point(18, 474)
$logBox.Size = New-Object System.Drawing.Size(730, 116)
$logBox.Multiline = $true
$logBox.ScrollBars = 'Vertical'
$logBox.ReadOnly = $true
$logBox.BackColor = [System.Drawing.Color]::FromArgb(15, 23, 42)
$logBox.ForeColor = [System.Drawing.Color]::FromArgb(226, 232, 240)
$logBox.Font = New-Object System.Drawing.Font('Consolas', 8)
$form.Controls.Add($logBox)

$docBtn = New-Object System.Windows.Forms.Button
$docBtn.Text = '手工步骤'
$docBtn.Location = New-Object System.Drawing.Point(572, 598)
$docBtn.Size = New-Object System.Drawing.Size(90, 30)
$docBtn.FlatStyle = 'Flat'
$form.Controls.Add($docBtn)

$refreshBtn = New-Object System.Windows.Forms.Button
$refreshBtn.Text = '重新检查'
$refreshBtn.Location = New-Object System.Drawing.Point(476, 598)
$refreshBtn.Size = New-Object System.Drawing.Size(90, 30)
$refreshBtn.FlatStyle = 'Flat'
$form.Controls.Add($refreshBtn)

$exitBtn = New-Object System.Windows.Forms.Button
$exitBtn.Text = '退出'
$exitBtn.Location = New-Object System.Drawing.Point(668, 598)
$exitBtn.Size = New-Object System.Drawing.Size(80, 30)
$exitBtn.FlatStyle = 'Flat'
$form.Controls.Add($exitBtn)

# ---------------------------------------------------------------- 事件
$num.Add_ValueChanged({ Update-Preview })
$refreshBtn.Add_Click({ Update-Info; Write-Log ('重新检查：未分配 ' + $script:Info.UnallocGB + ' GB') })
$goBtn.Add_Click({ Do-Shrink ([int]$num.Value) })
$exitBtn.Add_Click({ $form.Close() })
$form.Add_FormClosing({
    if ($script:Busy) {
        if ([System.Windows.Forms.MessageBox]::Show('正在压缩分区，此时退出有风险，确定要退出吗？', '确认', 'YesNo', 'Warning') -ne 'Yes') { $_.Cancel = $true }
    }
})

$docBtn.Add_Click({
    $t = @"
【手工等价步骤】
1. Win + X → 磁盘管理
2. 右键 C 盘 → 压缩卷
3. 输入要压缩的 MB 数（120 GB 就填 122880）
4. 点「压缩」
5. 压缩完那块空间显示为「未分配」，不要右键新建分区

【命令行等价】
`$c   = Get-Partition -DriveLetter C
`$sup = Get-PartitionSupportedSize -DriveLetter C
`$new = `$c.Size - 120GB          # 想压出 120 GB
Resize-Partition -DriveLetter C -Size `$new

【为什么有时压不到想要的大小】
C 盘上有不可移动的文件（休眠文件、页面文件、系统还原点、MFT 保留区）
会挡住压缩边界。可以先关闭休眠再试：
    powercfg /h off

【压缩完要注意】
- 不要给未分配空间新建分区，否则 macOS 安装器无法把它抹成 APFS
- 重启进 OpenCore，在安装器里选这块空间抹成 APFS
- macOS 装完后 Windows 可能被排回第一启动项，需重跑 OpenCore 部署助手第 ⑦ 步
"@
    $dlg = New-Object System.Windows.Forms.Form
    $dlg.Text = '手工步骤与原理'
    $dlg.Size = New-Object System.Drawing.Size(680, 560)
    $dlg.StartPosition = 'CenterParent'
    $dlg.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $tb = New-Object System.Windows.Forms.TextBox
    $tb.Location = New-Object System.Drawing.Point(12, 12)
    $tb.Size = New-Object System.Drawing.Size(640, 440)
    $tb.Multiline = $true
    $tb.ScrollBars = 'Vertical'
    $tb.ReadOnly = $true
    $tb.Text = $t
    $tb.Font = New-Object System.Drawing.Font('Consolas', 9)
    $dlg.Controls.Add($tb)
    $cb = New-Object System.Windows.Forms.Button
    $cb.Text = '复制全文'
    $cb.Location = New-Object System.Drawing.Point(440, 462)
    $cb.Size = New-Object System.Drawing.Size(100, 30)
    $cb.Add_Click({ Set-Clipboard -Value $t; $cb.Text = '已复制' })
    $dlg.Controls.Add($cb)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = '关闭'
    $ok.Location = New-Object System.Drawing.Point(550, 462)
    $ok.Size = New-Object System.Drawing.Size(90, 30)
    $ok.Add_Click({ $dlg.Close() })
    $dlg.Controls.Add($ok)
    $dlg.CancelButton = $ok
    [void]$dlg.ShowDialog($form)
})

$form.Add_Shown({
    Write-Log ($script:AppName + ' v' + $script:Version + '（构建 ' + $script:BuildDate + '）已启动')
    if (Update-Info) {
        $i = $script:Info
        Write-Log ('磁盘 ' + $i.DiskTotalGB + ' GB，C 盘 ' + $i.CSizeGB + ' GB，可用 ' + $i.CFreeGB + ' GB')
        Write-Log ('可压缩上限 ' + $i.MaxShrinkGB + ' GB，当前未分配 ' + $i.UnallocGB + ' GB')
        if ($i.UnallocGB -ge 100) {
            Write-Log ('空间已就绪（未分配 ' + $i.UnallocGB + ' GB），无需再压缩')
        } else {
            Write-Log '【提示】C 盘尚未压缩，装 macOS 前需要先腾出约 120 GB'
        }
    }
})

[void]$form.ShowDialog()