# G83-Hackintosh

**当前版本：v1.2.0** ｜ 构建日期：2026-12-11 ｜ [更新记录](#更新记录)

dynabook G83（i5-1145G7 / Tiger Lake）黑苹果 **OpenCore EFI 部署助手** —— 图形化一键脚本。

把原本需要手敲命令、手动编辑 config.plist、手动挂载 ESP 的流程，做成一个带状态检测的图形界面。每一步都会告诉你 **做完了没有、没做完是什么问题、需要下载什么**。

配套 EFI 来自 [xiananliu/g83-11gen-hackintosh-tahoe-efi](https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi)（OpenCore 1.0.8 RELEASE，支持 macOS Sequoia 15.8.x）。

---

## 适用机型

| 项目 | 说明 |
|---|---|
| 机型 | dynabook G83 系列（G83/HU、G83/HS） |
| CPU | Intel Core i5-1145G7 / i5-1135G7（Tiger Lake，4 核 8 线程） |
| 核显 | Intel Iris Xe（`0x9A49`），由 WhateverXe + Lilu 注入驱动 |
| 机型标识 | `MacBookPro16,2` |
| 系统 | macOS Sequoia 15.8.x |

**前提条件**

- BIOS 中关闭 **Secure Boot**（Clash 黑苹果必须关闭，Win11 侧用 `LabConfig` 绕过校验）
- 磁盘为 **GPT** 分区表
- 如为双系统，Windows 侧 **BitLocker 必须先解密**

---

## 文件说明

仓库里一共三个工具，各自独立，互不依赖。

| 文件 | 用途 |
|---|---|
| `启动部署助手.cmd` + `OpenCore部署助手.ps1` | **引导部署**：下载 EFI、生成三码、写进 ESP、建 OpenCore 启动项 |
| `启动macOS安装助手.cmd` + `macOS启动安装助手.ps1` | **安装准备**：把恢复镜像写进 U 盘、检查并压缩 C 盘 |
| `启动macOS压缩助手.cmd` + `macOS系统C盘压缩助手.ps1` | **单独压盘**：只想腾空间时用这个，界面更专注 |
| `macOS装机助手.command` + `macOS装机助手.sh` | **macOS 侧收尾**：在装好的 macOS 里检查显卡加速、磁盘布局、EFI、时间、kext、硬件功能 |

前三组都是 `.cmd` + `.ps1` 两个文件放同一目录，双击 `.cmd` 即可，主程序为 UTF-8 with BOM 编码，中文不会乱码。最后一组是给 macOS 用的：两个文件一起拷到 macOS 桌面，双击 `.command` 运行。

> 早先的 `恢复盘制作助手.ps1` 已更名为 `macOS启动安装助手.ps1`。旧名字容易被理解成"做数据恢复盘"，实际它做的是 macOS 启动盘 + 安装前准备，所以改了名。
>
> 早先的 `压缩C盘助手.ps1` 已更名为 `macOS系统C盘压缩助手.ps1`，点明「系统盘」和「给 macOS 腾空间」两件事，避免被当成通用的磁盘清理盘工具。

---

## 使用方式

1. 下载两个文件到同一目录
2. 双击 **`启动部署助手.cmd`**，UAC 弹窗点「是」
3. 点右上角 **「一键全部执行」**，或按卡片逐个点「执行」

工作目录固定在 `%USERPROFILE%\OpenCoreDeploy`，下载的压缩包、解压出的 EFI、生成的启动项 GUID 都存在这里，重跑不会重复下载。

---

## 界面构成

- **本机环境**：自动检测管理员权限、系统版本、系统盘分区表类型、Secure Boot 状态、BitLocker 状态
- **七个步骤卡片**：每张卡显示状态徽标（`✔ 已完成` / `✘ 未完成`）、**具体问题描述**、执行按钮
- **日志窗口**：实时打印每一步的动作与报错
- **下载链接区**：四个必要资源，点击直接在浏览器打开

---

## 七个步骤与检测逻辑

| 步骤 | 检测依据 | 未完成时的提示 |
|---|---|---|
| ① 下载并解压 EFI 包 | 文件存在且 > 40 MB，且能定位到含 `OC` 的 EFI 目录 | 「EFI 包不完整（当前 xx MB，应约 51 MB），请重新下载」 |
| ② 准备 OpenCore 工具 | 找到 `macserial.exe` 与 `ocvalidate.exe` | 「缺少工具：macserial.exe ocvalidate.exe」 |
| ③ 生成三码并写入 | 读 config.plist，校验 SN 长度=12、MLB≥13、UUID、ROM 四项 | 「以下字段未填写或格式不对：序列号、ROM（原版 EFI 这四项为空，必须自己生成）」 |
| ④ 校验 config.plist | 实际调用 `ocvalidate`，输出须含 `No issues found` | 「校验未通过：<第一条错误原文>」 |
| ⑤ 部署 EFI 到 ESP | 挂载 ESP，检查 `\EFI\OC\OpenCore.efi` 是否存在 | 「ESP 中还没有 OpenCore，点按钮部署」 |
| ⑥ 创建 OpenCore 启动项 | 枚举固件启动项，查找 `OpenCore.efi` 关键字 | 「固件里还没有 OpenCore 启动项」 |
| ⑦ 设为第一启动项 | 在 `displayorder` 段内比较 OpenCore GUID 与 `{bootmgr}` 的先后位置 | 「OpenCore 不在第一位，开机可能直接进 Windows」 |

### 第 ③ 步做了什么

原版 EFI 的 `config.plist` 中，`SystemSerialNumber`、`MLB`、`SystemUUID`、`ROM` 四项**全部为空**，直接使用会导致 iCloud / iMessage / App Store 异常。本工具自动完成：

- 调用 `macserial` 生成 `MacBookPro16,2` 的序列号与 MLB
- 用系统 API 生成 UUID
- **自动读取本机物理网卡 MAC 地址**并转为 base64 作为 ROM 值
- 通过 XML 解析精确写回 plist，不破坏原有结构

### 第 ⑤ 步的安全性

只往 `ESP\EFI\` 目录中**增量合并**写入，不会删除已有的 `Microsoft` 目录，因此不会破坏 Windows 引导。

---

## 需要下载的资源

| 资源 | 用途 | 链接 |
|---|---|---|
| EFI-1.5.3.zip | 项目 EFI 包（约 51 MB） | [下载](https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi/releases/latest/download/EFI-1.5.3.zip) |
| OpenCore-1.0.8-RELEASE.zip | 提供 macserial / ocvalidate（约 60 MB） | [下载](https://github.com/acidanthera/OpenCorePkg/releases/download/1.0.8/OpenCore-1.0.8-RELEASE.zip) |
| WhateverXe-Graphics-0.4.6.pkg | 核显运行组件（**装完系统后必装**） | [下载](https://github.com/b00t0x/WhateverXe-Graphics/releases/download/v0.4.6/WhateverXe-Graphics-0.4.6.pkg) |
| TGLDmic-HAL-startup-fix.pkg | 内置麦克风组件（**装完系统后必装**） | [下载](https://github.com/xiananliu/TGLDmic-HAL-Fix/releases/download/hal-startup-fix-1/TGLDmic-HAL-startup-fix.pkg) |

> 自动下载失败时（GitHub 线路波动），可手动下载后放入 `%USERPROFILE%\OpenCoreDeploy`，工具会跳过下载直接解压。

---

## 配套工具：macOS启动安装助手（v1.4.0）

原名 `恢复盘制作助手`。「恢复盘」容易被理解成做数据恢复用的盘，其实它做的是 macOS 启动盘和安装前准备，所以改成了现在这个名字。

界面分四区：① 恢复镜像 ② 目标 U 盘 ③ 一键写入 ④ 磁盘空间。

**只动 U 盘，不碰本机磁盘**

- 列表只收 `BusType = USB` 的磁盘，本机 NVMe / SATA / 虚拟盘**根本不会出现**在候选里
- 点写入前会**重新拿磁盘对象复核一次**，只要总线类型不是 USB、或带 `IsBoot` / `IsSystem` 标记，立即拦截并在日志里写明原因
- C 盘压缩功能同样有反向保护：如果 C 盘恰好位于 USB 设备上，直接拒绝
- 已用 7 组用例验证：本机 NVMe、本机 SATA、USB 3.7 GB、USB 7.9 GB、USB 8.0 GB、USB 117 GB、设备拔出后

**容量门槛 8 GB**

- 小于 8 GB 的 U 盘在列表里直接标红：`E:  3.72 GB  FAT32  ⚠ 小于 8 GB，无法制作`
- 点写入会被拦下，弹窗说明「恢复镜像 884 MB，但镜像、校验文件与 FAT32 簇开销加起来至少要 8 GB 才稳妥」
- 如果插的盘全部小于 8 GB，下方红字会整体提示换盘

**它能做什么**

- 插入 U 盘后自动识别，列出盘符、容量、文件系统、卷标
- 自动扫描桌面 / 下载 / 脚本目录找 `BaseSystem.dmg` + `BaseSystem.chunklist`，找不到会提示
- **内置苹果官方恢复镜像下载器**，不依赖 Python：直接请求 `osrecovery.apple.com`，把 843 MB 的 `BaseSystem.dmg` 下到桌面
- 点「一键写入」后自动完成：格式化为 FAT32（卷标 `OCRECOVERY`）→ 建 `com.apple.recovery.boot` → 拷贝两个文件 → SHA256 比对 → chunklist 分块校验 → 完成提示
- U 盘若是全新未分区（无盘符），会自动 `Initialize-Disk` + `New-Partition` 分配盘符再往下走
- **启动即检查 C 盘压缩状态**：显示磁盘总容量、C 盘大小、可用空间、最多可压出多少、当前未分配多少；未压缩时标红并写进日志
- **「压缩磁盘…」按钮**：弹窗里填要压出多少 GB（默认 120，上限自动算），确认后自动执行 `Resize-Partition`
- 右下角「技术说明」列出每一步手工等价命令（`Format-Volume`、`diskpart`、`Copy-Item`、`Get-FileHash`），以及 Rufus / Etcher 为什么不能用
- 底栏蓝色 **「装机步骤」** 按钮：从「完全关机」到「第一次进 macOS 桌面」的六步全程，含磁盘工具抹 APFS 的两个绝对禁区、装完后的启动顺序修复、`RealTimeIsUniversal` 时间修复命令，可一键复制全文

**磁盘检查的判定逻辑**

| 当前未分配 | 界面显示 | 含义 |
|---|---|---|
| ≥ 100 GB | ✔ 空间已就绪 | 可以直接去装 |
| < 100 GB | ✘ C 盘未压缩 | 需要点「压缩磁盘…」 |

上限怎么来的：`Get-PartitionSupportedSize` 给出 C 盘能缩到的最小值（本机 56.13 GB），`当前大小 − 最小值` 就是最多能压出的量（本机 181 GB）。想压更多就把休眠关掉（`powercfg /h off`）或把虚拟内存挪到别的盘，再点「重新检查」。

**内置下载器的请求细节**

```
1. GET  http://osrecovery.apple.com/                 → 取 Set-Cookie 里的 session
2. POST http://osrecovery.apple.com/InstallationPayload/RecoveryImage
   Content-Type: text/plain
   body 用 \n 分隔（不是 &）：
     cid=<16位随机HEX>   ← 必须 16 位，32 位会被拒（Bad cid length）
     sn=00000000000000000
     bid=Mac-937A206F2EE63C01
     k=<64位随机HEX>
     fg=<64位随机HEX>
     os=default
   响应：AP 产品 / AU 镜像地址 / AT 镜像会话 / CU 校验文件地址 / CT 校验会话
3. GET AU，请求头 Cookie: AssetToken=<AT>
4. GET CU，请求头 Cookie: AssetToken=<CT>
```

**为什么不能简单拷文件**

OpenCore 只能读 FAT32 和 HFS+。U 盘如果是 exFAT / NTFS，把 `BaseSystem.dmg` 拷进去开机会完全不认，必须重新格式化成 FAT32。另外路径和文件名是写死的：`com.apple.recovery.boot\BaseSystem.dmg`，少一个目录或改一个字母都找不到。

---

## 七步之后：安装前必读

**七步全绿只代表「引导」搭好了**——EFI 进了 ESP、OpenCore 启动项建好、顺序设对。真正开始装 macOS 之前，还差两样东西。工具右下角有 **「安装必读」** 按钮，完整内容都在里面（可一键复制）。

### 第一步：给 macOS 腾空间

- 建议把 C 盘从 237 GB 压到 115 GB 左右，空出 **约 120 GB 未分配空间**
- 压缩完**不要新建分区**，让磁盘工具在安装时自己格式化
- 图形工具：打开 `macOS系统C盘压缩助手`，填 `120` 点「开始压缩」；或用 `macOS启动安装助手` 的 ④ 区
- 手工操作：`Win+X` → 磁盘管理 → 右键 C 盘 → 压缩卷 → 输入 `122880`（单位 MB）
- 如果压缩上限不到 120 GB，先关闭休眠（管理员 CMD 执行 `powercfg /h off`）再试

### 第二步：准备恢复镜像

需要一个约 **884 MB** 的 `BaseSystem.dmg` + `BaseSystem.chunklist`，放在 `com.apple.recovery.boot` 文件夹里（文件夹名一个字都不能改）。

**本机 ESP 只有 256 MB，装不下**，所以只能另找地方放：

**方案 A｜U 盘（推荐）**

- 8 GB 以上 U 盘，格式化为 FAT32
- 根目录建 `com.apple.recovery.boot`，把两个文件放进去
- 插着开机，OpenCore 选单里就会出现「macOS Base System」
- 做完 U 盘还能留着备用，不动机器上任何分区

**方案 B｜内置小分区**

- 在压缩出来的空间尾部划一个 1.2 GB 的 FAT32 分区，卷标 `OCRECOVERY`
- 跟之前那台 G83 的做法一样，把 `com.apple.recovery.boot` 放进去
- 不占 U 盘，但要在 Windows 里多一次分区操作

### 然后才开始装

重启 → 开机按 **F12** → 选 OpenCore → 选「macOS Base System」→ 进入恢复环境 → 磁盘工具 → 把 120 GB 未分配空间抹成 **APFS** → 开始安装。

### 两条必须记住的

1. **安装器里只能选「未分配的空间」**。它和 Windows 的 C 盘（显示为主分区 1xx GB）只差不到 1 GB，看错就全没了。如果弹出「需要格式化此分区」，立刻取消，说明选错了。
2. **装完 macOS 后，Windows 会把自己排回第一启动项**，需要重新跑本工具的第 ⑦ 步，把 OpenCore 调回第一顺位，否则开机会直接进 Windows。

### 恢复镜像怎么下

用 OpenCorePkg 自带的 `macrecovery`。以 Sequoia 15.8 为例：

```
cd OpenCorePkg\Utilities\macrecovery
python macrecovery.py -b Mac-937A206F2EE63C01 -m 00000000000000000 -o com.apple.recovery.boot -n BaseSystem download
```

下载完成后脚本会自动做分块校验，输出 `Image verification complete!` 才算成功。

---

## 装完系统后必做的两件事

不装这两个包，会出现 **桌面纯白、鼠标卡顿、显卡无加速**——`system_profiler SPDisplaysDataType` 显示 `No Kext Loaded`、VRAM 仅 7 MB。

1. 安装 `WhateverXe-Graphics-0.4.6.pkg` 并重启
2. 安装 `TGLDmic-HAL-startup-fix.pkg` 并重启

成功后应显示：`Intel Iris Xe Graphics`、`VRAM 1536 MB`、`Metal 2`。

---

## macOS 侧工具：macOS装机助手（v1.0.0）

Windows 上的三个工具管到「能进恢复环境」为止，剩下的活要在 macOS 里干。`macOS装机助手.sh` 就是这个角色，只依赖 macOS 自带的 bash，不用装任何东西。

**怎么跑起来**

```bash
# 两个文件拷到 macOS 桌面后，终端里执行一次授权
chmod +x ~/Desktop/macOS装机助手.command
chmod +x ~/Desktop/macOS装机助手.sh
```

授权后双击 `macOS装机助手.command` 就行，终端自动打开并进入菜单。若被 Gatekeeper 拦住（提示「来自身份不明的开发者」），右键 → 打开 → 仍要打开。

**菜单八项**

| 选项 | 做什么 |
|---|---|
| 1 | 系统概览与显卡加速检查（`system_profiler`，看 VRAM 是否 1536 MB、Metal 是否生效） |
| 2 | 磁盘布局（`diskutil list`，确认 ESP / Windows / macOS 三个卷都在、大小对得上） |
| 3 | OpenCore EFI 检查 + 备份到桌面 |
| 4 | 时间时区修复（双系统必做，与 Windows 的 UTC 设置对照） |
| 5 | 第三方 kext 加载情况（Lilu / WhateverGreen / VirtualSMC / AppleALC…） |
| 6 | 硬件功能自检（Wi-Fi、蓝牙、音频、电池、亮度、睡眠） |
| 7 | 常用系统调整（允许任何来源、显示隐藏文件等） |
| 8 | 生成诊断报告到桌面，可直接拖进对话 |

全程以只读为主，涉及写入的每一步都会单独问 `y/N`。

---

## 注意事项

- **第 ⑤⑥⑦ 步会修改 ESP 分区与 UEFI 启动项**，请确认系统盘为 GPT 且为 UEFI 启动
- 双系统场景下，**先装 macOS 再装 Windows**；Windows 安装完成后会把启动顺序改回指向自己，需要重新执行第 ⑦ 步把 OpenCore 调回第一顺位
- 仓库中 EFI 的版权归各上游项目所有，本工具仅提供部署自动化，不含任何 EFI 二进制文件

---

## 更新记录

### macOS启动安装助手 v1.4.0 — 2026-12-11

**新增「装机步骤」按钮**

- 底栏加蓝色按钮「装机步骤」，把从「完全关机」到「第一次进 macOS 桌面」的六步全程写进程序里：关机不重启、F12 选 UEFI 项、OpenCore 选单选 macOS Base System、磁盘工具必须先「显示所有设备」再分区成 APFS、安装期间 2~3 次重启都要重选 U 盘、首次配置
- 同步收录两个绝对禁区：不要在磁盘工具里抹整块磁盘、分区时别动 Windows 分区
- 收录装完之后的两件事：Windows 抢回第一启动项要重跑部署助手第 ⑦ 步；时间差 8 小时要执行 `reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f`
- 弹窗支持「复制全文」，可粘到手机或另一台机器上看
- 对话框重构成通用函数 `Show-DocDialog`，「技术说明」与「装机步骤」共用，按窗口尺寸自动排布

**新增 macOS 侧工具**

- `macOS装机助手.sh` + `macOS装机助手.command`：在 macOS 里跑，八项菜单做装完后的检查与收尾

### macOS系统C盘压缩助手 v1.1.0 — 2026-12-11

**改名**

- `压缩C盘助手` → `macOS系统C盘压缩助手`，程序名、窗口标题、启动器、桌面文件夹、仓库文件名同步变更
- 旧文件 `压缩C盘助手.ps1` / `启动压缩助手.cmd` 已从仓库移除
- 窗口标题后缀改为「给 macOS 腾出未分配空间」

### macOS启动安装助手 v1.3.0 — 2026-12-11

**改名**

- `恢复盘制作助手` → `macOS启动安装助手`，程序名、窗口标题、启动器、桌面文件夹、仓库文件名同步变更
- 旧文件 `恢复盘制作助手.ps1` / `启动恢复盘助手.cmd` 已从仓库移除，避免与新名字并存造成混淆
- 窗口标题后缀改为「启动盘制作 · 磁盘压缩 · 安装准备」，一眼看清覆盖范围

**同批新增**

- 独立工具 `macOS系统C盘压缩助手.ps1`：只想腾空间时用，界面专注压缩，不掺做盘流程

### macOS启动安装助手 v1.2.0 — 2026-12-11

**安全加固**

- **只认 USB 移动盘**：候选列表只收 `BusType = USB`，本机磁盘不会出现；写入前再用 `Get-Disk` 复核总线类型与 `IsBoot` / `IsSystem` 标记，任一不符立即拦截
- **容量门槛 8 GB**：小于 8 GB 在列表内标红「⚠ 小于 8 GB，无法制作」，点写入会弹窗拒绝；全部盘都太小时整区红字提示换盘
- C 盘压缩新增反向保护：C 盘若位于 USB 设备上则拒绝压缩
- 新增 `Test-UsbTarget` 函数集中判定，7 组用例覆盖本机 NVMe / SATA / 3.7 GB / 7.9 GB / 8.0 GB / 117 GB / 设备拔出

**改进**

- 全新 U 盘（无分区无盘符）自动 `Initialize-Disk` + `New-Partition` 后继续写入
- 写入日志改为 ①准备分区 ②格式化 ③chunklist ④dmg ⑤校验，步骤号固定不跳号

### macOS启动安装助手 v1.1.0 — 2026-12-11

**新增**

- **④ 磁盘空间区**：启动自动检查 C 盘是否已压缩，显示磁盘总容量、C 盘大小、可用空间、最多可压出多少、当前未分配多少；未压缩时标红并写进日志
- **「压缩磁盘…」按钮**：弹窗显示容量明细，用户填要压出的 GB 数（默认 120），实时预览压缩后的 C 盘大小，二次确认后执行 `Resize-Partition`
- 输入校验：非整数、小于 10 GB、超过 `Get-PartitionSupportedSize` 上限都会拦下并给出解决办法（关休眠 / 挪虚拟内存）
- 「重新检查」按钮随时刷新；窗口高度 800 → 920

**说明**

- 压缩使用 Windows 原生 `Resize-Partition`，不是模拟磁盘管理手点，效果与「压缩卷」一致
- 压缩完不会自动建分区，留给 macOS 安装器的磁盘工具

### v1.2.0 — 2026-12-11

**新增**

- **「安装必读」弹窗**：右下角新增按钮，写明七步之后还差什么——压缩磁盘腾出 120 GB、准备恢复镜像、U 盘与内置小分区两种方案、装机顺序、两条防误删警告
- 弹窗内提供「复制全文」，日志里七步全绿时自动提示还有两步没做（只提示一次）
- README 增加「七步之后：安装前必读」章节，含 `macrecovery` 下载命令

### v1.1.0 — 2026-12-11

**修复**

- **第 ③ 步报「config.plist 里找不到键：SystemSerialNumber」**：三码位于 `PlatformInfo → Generic` 嵌套层，旧版只在 plist 根层 `dict` 里查找，因此永远找不到。改为按 `PlatformInfo/Generic` 逐层导航后再读写。
- **三码写入后 EFI 无法解析**：`XmlDocument.Save()` 保存时会自动给 DOCTYPE 追加一个空的内部子集 `[]`，变成 `"...PropertyList-1.0.dtd"[]>`，导致 `ocvalidate` 与 OpenCore 解析器报 `Couldn't parse serialized file`。保存后增加 DOCTYPE 还原处理。
- 读取 plist 时显式设置 `XmlResolver = $null`，断网环境下不再尝试解析 DTD。

**新增**

- 界面显示版本号：标题栏、标题右侧版本徽标、副标题右侧构建日期与仓库地址、环境信息栏末位
- 日志首行打印启动版本与构建日期
- 启动器窗口标题带版本号

### v1.0.0 — 2026-12-11

- 首个版本：七步图形化流程（下载 EFI 包 / 准备工具 / 生成三码 / 校验 / 部署 ESP / 创建启动项 / 设置启动顺序）

---

## 致谢

- [OpenCore](https://github.com/acidanthera/OpenCorePkg)
- [WhateverXe](https://github.com/b00t0x/WhateverXe) / [WhateverXe Graphics](https://github.com/b00t0x/WhateverXe-Graphics)
- [wex-modified-edition](https://github.com/xiananliu/wex-modified-edition)
- [TGLDmic](https://github.com/labrouss/TGLDmic) / [TGLDmic-HAL-Fix](https://github.com/xiananliu/TGLDmic-HAL-Fix)
- [g83-11gen-hackintosh-tahoe-efi](https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi)

## 许可

本项目脚本部分采用 MIT 许可。所引用的第三方组件版权归各自上游所有。