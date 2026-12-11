# G83-Hackintosh

dynabook G83/HU（i5-1145G7，Iris Xe）黑苹果全流程工具集。

**当前版本：双系统版本 v1.4.0 ｜ 单系统版本 v1.0.0** ｜ 构建日期：2026-12-11 ｜ [更新记录](#更新记录)

本仓库按安装目标分成两条线，两套工具互不干扰，按你要装成什么样选一条走：

- **`双系统版本/`** —— 保留原来的 Windows，在硬盘尾部腾出空间再装 macOS
- **`单系统版本/`** —— 整块硬盘只装 macOS，Windows 不留（全新机器、或愿意整盘重来）

拿不准就往下看对照表。

---

## 两个版本怎么选

| | 双系统版本 | 单系统版本 |
|---|---|---|
| 适用场景 | 机器还要用 Windows，双系统切换 | 一块盘只装 macOS，或者机器原本就没有系统 |
| 磁盘操作 | 压缩 C 盘，空出约 120 GB 未分配 | 整盘抹掉，全部归 macOS |
| 引导放在哪 | 写进本机已有的 ESP（250 MB） | 写进 U 盘自带的 EFI 分区（300 MB） |
| 恢复镜像放哪 | 另一个 U 盘（FAT32，卷标 OCRECOVERY） | 同一块 U 盘的第二分区（FAT32，OCRECOVERY） |
| 装完还要做什么 | 抢回第一启动项 + 修 8 小时时差 | 把 OpenCore 从 U 盘搬进内置盘 |
| 数据风险 | 只动未分配空间，Windows 可回退 | 整盘清空，不可回退 |
| 需要的工具 | 部署助手 → 启动安装助手 → macOS装机助手 | 部署助手 → 单系统盘 → 单系统收尾 |

一句话区别：**双系统是「从 Windows 里挤出一块地」，单系统是「把地全部推平重铺」**。

---

## 目录结构

```
G83-Hackintosh/
├── README.md
├── 双系统版本/
│   ├── OpenCore部署助手.ps1          + 启动部署助手.cmd
│   ├── macOS启动安装助手.ps1         + 启动macOS安装助手.cmd
│   ├── macOS系统C盘压缩助手.ps1      + 启动macOS压缩助手.cmd
│   └── macOS装机助手.sh              + macOS装机助手.command
└── 单系统版本/
    ├── OpenCore部署助手.ps1          + 启动部署助手.cmd
    ├── macOS单系统装机助手.ps1       + 启动macOS单系统盘.cmd
    └── macOS单系统收尾.sh            + macOS单系统收尾.command
```

两个版本里都放了一份 `OpenCore部署助手`，内容完全相同 —— 这样下载哪个文件夹都是即拿即用，不用再回头找。

Windows 工具都是 `.cmd` + `.ps1` 两个文件放同一目录，双击 `.cmd` 即可（会自动申请管理员权限）。主程序为 UTF-8 with BOM，中文不会乱码。macOS 工具是 `.command` + `.sh`，放桌面，授权一次后双击 `.command`。

---

## 适用机型与前置条件

- **目标机**：dynabook G83/HU，i5-1145G7，Iris Xe 显卡（`0x9A49`），BIOS 8.60
- **系统**：macOS Sequoia 15.8.x（board-id `Mac-937A206F2EE63C01`）
- **BIOS 三项**：Secure Boot 关闭、Boot Mode 设 UEFI、SATA/NVMe 设 AHCI
- **EFI 来源**：`xiananliu/g83-11gen-hackintosh-tahoe-efi`，由部署助手第①步自动下载解压到 `%USERPROFILE%\OpenCoreDeploy`

---

# 版本一：双系统版本

保留 Windows，装成 Windows + macOS 双系统。

## 工具链与执行顺序

**顺序不能乱**：先把引导搭好，再腾空间，再做盘，最后装机。

```
① OpenCore部署助手      七步：下载 EFI → 三码 → 校验 → 写 ESP → 建启动项 → 设第一顺位
② macOS系统C盘压缩助手   （或 启动安装助手的④区）压缩 C 盘，空出约 120 GB
③ macOS启动安装助手     把 BaseSystem.dmg 写进 U 盘，做成 OCRECOVERY 恢复盘
④ 关机 → F12 → 装机                                    ← 见「装机步骤」按钮
⑤ macOS装机助手         进桌面后跑：显卡、磁盘、EFI、时间、kext、硬件自检
```

## 工具说明

### OpenCore部署助手

七个步骤，每步都有状态徽标（`✔ 已完成` / `✘ 未完成`）、具体问题描述和执行按钮，也可以点「一键全部执行」一路跑完。工作目录固定在 `%USERPROFILE%\OpenCoreDeploy`，重跑不会重复下载。

| 步骤 | 检测依据 | 未完成时的提示 |
|---|---|---|
| ① 下载并解压 EFI 包 | 文件存在且 > 40 MB，且能定位到含 `OC` 的 EFI 目录 | 「EFI 包不完整（当前 xx MB，应约 51 MB），请重新下载」 |
| ② 准备 OpenCore 工具 | 找到 `macserial.exe` 与 `ocvalidate.exe` | 「缺少工具：macserial.exe ocvalidate.exe」 |
| ③ 生成三码并写入 | 读 config.plist，校验 SN 长度=12、MLB≥13、UUID、ROM 四项 | 「以下字段未填写或格式不对（原版 EFI 这四项为空，必须自己生成）」 |
| ④ 校验 config.plist | 实际调用 `ocvalidate`，输出须含 `No issues found` | 「校验未通过：<第一条错误原文>」 |
| ⑤ 部署 EFI 到 ESP | 挂载 ESP，检查 `\EFI\OC\OpenCore.efi` 是否存在 | 「ESP 中还没有 OpenCore，点按钮部署」 |
| ⑥ 创建 OpenCore 启动项 | 枚举固件启动项，查找 `OpenCore.efi` 关键字 | 「固件里还没有 OpenCore 启动项」 |
| ⑦ 设为第一启动项 | 在 `displayorder` 段内比较 OpenCore GUID 与 `{bootmgr}` 的先后位置 | 「OpenCore 不在第一位，开机可能直接进 Windows」 |

第 ③ 步做的事：原版 EFI 的 `SystemSerialNumber`、`MLB`、`SystemUUID`、`ROM` 四项全空，直接用会导致 iCloud / iMessage / App Store 异常。工具会调 `macserial` 生成 `MacBookPro16,2` 的序列号与 MLB、用系统 API 生成 UUID、读取本机物理网卡 MAC 转 base64 作为 ROM，再按 XML 精确写回，不破坏原有结构。

### macOS系统C盘压缩助手（v1.1.0）

单独压盘用，界面只做这一件事：读 `Get-PartitionSupportedSize` 算出可压上限，填 GB 数执行 `Resize-Partition`。

**压缩完不要新建分区**，让 macOS 磁盘工具在安装时自己格式化。

### macOS启动安装助手（v1.5.0）

界面四区：① 恢复镜像 ② 目标 U 盘 ③ 一键写入 ④ 磁盘空间，底栏四个按钮：校验 U 盘 / 技术说明 / 装机步骤 / 退出。

**只动 U 盘，不碰本机磁盘**

- 列表只收 `BusType = USB` 的磁盘，本机 NVMe / SATA / 虚拟盘根本不会出现在候选里
- 点写入前重新拿磁盘对象复核一次，总线类型不是 USB、或带 `IsBoot` / `IsSystem` 标记，立即拦截
- C 盘压缩功能同样有反向保护：C 盘恰好位于 USB 设备上时直接拒绝
- 已用 7 组用例验证：本机 NVMe、本机 SATA、3.7 GB / 7.9 GB / 8.0 GB / 117 GB U 盘、设备拔出

**容量门槛 8 GB**：小于 8 GB 的盘在列表里标红，点写入会被拦下并说明原因。

**能做**：自动识别 U 盘 → 扫描桌面/下载/脚本目录找镜像 → 内置苹果官方恢复镜像下载器（不依赖 Python）→ 一键写入（格式化 FAT32 卷标 `OCRECOVERY` → 建目录 → 拷两个文件 → SHA256 → 分块校验）→ 全新未分区的 U 盘自动 `Initialize-Disk` 分配盘符 → 启动即检查 C 盘压缩状态 → 「压缩磁盘…」弹窗 → 「校验 U 盘」→「技术说明」「装机步骤」。

**「校验 U 盘」按钮（v1.5.0 新增）**

只读检查，不重写任何东西，三五秒出结果：文件大小 → chunklist 分块校验（85 块）→ SHA256（本机有源镜像时）。三项全过才报「可以直接拿去开机」。

为什么必须手动验一遍：拷贝中断时 FAT32 会先落文件长度再落数据，一个 444 MB 的半截文件在资源管理器里看起来完全正常，卷剩余空间也正常，只有比对大小和分块哈希才看得出来。实测截断样本 85 块里 41 块对不上，直接判失败。做完盘、U 盘拔插过、或者放久了想起来不放心，点一下就行。

**磁盘检查判定**：未分配 ≥ 100 GB 显示 `✔ 空间已就绪`；不足显示 `✘ C 盘未压缩`。

### macOS装机助手（v1.0.0）

装完第一次进 macOS 桌面后跑，八项菜单：系统概览与显卡、磁盘布局、EFI 检查+备份、时间时区、kext 加载、硬件自检、常用调整、生成诊断报告。只依赖系统自带 bash。

```bash
chmod +x ~/Desktop/macOS装机助手.command
chmod +x ~/Desktop/macOS装机助手.sh
```

授权后双击 `.command`。被 Gatekeeper 拦住就右键 → 打开 → 仍要打开。

---

# 版本二：纯 macOS 单系统版本

一块盘只装 macOS，Windows 不留。

## 工具链与执行顺序

```
① OpenCore部署助手          只跑第①②③④步：拿到 EFI + 三码，不必写本机 ESP
② macOS单系统装机助手       做「二合一」U 盘：EFI 分区放 OpenCore + OCRECOVERY 放镜像
③ 关机 → F12 → 整盘抹掉 → 安装                    ← 见「单系统步骤」按钮
④ macOS单系统收尾           把 OpenCore 从 U 盘搬进内置盘，之后拔 U 盘也能开机
```

## 工具说明

### OpenCore部署助手

和双系统版是同一份，但只用到前半段：下载 EFI、生成三码、`ocvalidate` 校验。第⑤~⑦步是往本机 ESP 写引导，单系统用不上 —— 引导要放 U 盘上，装机时整盘会被抹掉。

### macOS单系统装机助手（v1.0.0）

界面三区：① OpenCore EFI ② 恢复镜像 ③ 目标 U 盘，加一个绿色大按钮「一键制作单系统启动盘」。

**成品 U 盘三分区**

| 分区 | 大小 | 格式 | 放什么 |
|---|---|---|---|
| EFI | 300 MB | FAT32 | `\EFI\OC\OpenCore.efi` + `\EFI\BOOT\BOOTx64.efi` |
| OCRECOVERY | 2 GB | FAT32 | `\com.apple.recovery.boot\BaseSystem.dmg` + `.chunklist` |
| USB-DATA | 剩余 | exFAT | 平时还能当普通 U 盘存东西 |

**为什么这样分**：OpenCore 只认 FAT32；Windows 自带格式化不支持大于 32 GB 的 FAT32，所以余下空间单独给 exFAT，不浪费整块盘。

**内置的几道防呆**

- 只收 `BusType = USB` 的盘，写前再拿 `Get-Disk` 复核 `BusType` / `IsBoot` / `IsSystem`
- 小于 8 GB 拒写（EFI 51 MB + 镜像 884 MB + 簇开销）
- 拷完检查 `\EFI\OC\OpenCore.efi` 必须存在，缺 `BOOT\BOOTx64.efi` 会给出警告
- 自动读 config.plist 三码，有空项直接提示「iCloud / App Store 会异常」
- 分区用 `diskpart` 脚本（`clean` → `convert gpt` → `create partition efi size=300` → …），比图形界面稳

**底栏两个按钮**：技术说明（每步等价的手工命令，含 diskpart 全文）、单系统步骤（从做盘到第一次进桌面的八步，可一键复制）。

### macOS单系统收尾（v1.0.0）

装完进桌面后跑，七项菜单：

1. 系统概览与显卡加速（VRAM 是否 1536 MB、Metal 是否生效）
2. 磁盘布局（顺便判断是不是真的单系统 —— 还有 NTFS 分区会警告）
3. **把 OpenCore 写进内置盘** ★ 单系统必做
4. 时间与时区（单系统只设时区，不需要 `RealTimeIsUniversal`）
5. 第三方 kext 加载情况
6. 硬件自检（Wi-Fi / 蓝牙 / 音频 / 电池 / 亮度）
7. 生成诊断报告到桌面

第 3 项做的事：找 U 盘上的 `OC/OpenCore.efi` → 自动定位内置盘 EFI 分区并挂载 → 备份原有 EFI 到桌面 → 完整拷入 → 校验 `OC/OpenCore.efi`、`BOOT/BOOTx64.efi`、`config.plist` → 读三码 → `bless` 设为启动盘。

内建防呆：如果定位到的 EFI 分区就是 U 盘自己（两块盘卷标都是 `EFI`，很容易认错），直接中止，不会把 EFI 拷到自己身上。

---

## 两版差异对照（装机时最容易搞错的地方）

| 环节 | 双系统 | 单系统 |
|---|---|---|
| 磁盘工具里选什么 | 选那块 120 GB 的**未分配空间**，新建 APFS 卷 | 选**整块内置硬盘**，点「抹掉」 |
| 要不要关 Windows 分区 | 千万不能碰，只动空闲区 | 全都会被抹掉，备份好再动手 |
| 安装中重启 | 按 F12 选 U 盘 → OpenCore 里选 macOS Installer | 同样，U 盘全程不能拔 |
| 拔掉 U 盘能开机吗 | 能（OpenCore 在本机 ESP） | **不能**，必须先跑收尾第 3 项 |
| 时间 | Windows/macOS 差 8 小时，改注册表 | 只设时区 |
| 第一启动项 | 装完 Windows 会抢回去，重跑部署助手第⑦步 | 无 Windows，bless 一次即可 |

---

## 技术细节

### ESP 只有 250 MB，装不下镜像

G83 原机 ESP 是 250 MB，而 `BaseSystem.dmg` 有 884 MB，所以恢复镜像必须另找地方：双系统放 U 盘，单系统放 U 盘的第二分区（或压缩出的空间尾部划一个 1.2 GB FAT32 分区）。ESP 里只放 EFI，那个 51 MB 塞得下。

### 文件位置是写死的

```
com.apple.recovery.boot\BaseSystem.dmg
com.apple.recovery.boot\BaseSystem.chunklist
```

少一个目录、改一个字母，OpenCore 就找不到。OpenCore 只能读 FAT32 和 HFS+，U 盘若是 exFAT / NTFS，开机完全不认。

### 内置下载器的请求细节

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

等价于 OpenCorePkg 自带的 macrecovery：

```bash
cd OpenCorePkg/Utilities/macrecovery
python macrecovery.py -b Mac-937A206F2EE63C01 -m 00000000000000000 \
  -o com.apple.recovery.boot -n BaseSystem download
```

末尾出现 `Image verification complete!` 才算成功。

### 为什么不能用 Rufus / Etcher / UltraISO

它们只认 ISO / IMG 这类整盘镜像。`BaseSystem.dmg` 是苹果的磁盘映像，不是可写入的整盘镜像，写进去也起不来。恢复环境必须由 OpenCore 去读 FAT32 分区上的 `.dmg`。

---

## 装完必做的两件事（两版通用）

不装这两个包，会桌面纯白、鼠标卡顿、显卡无加速 —— `system_profiler SPDisplaysDataType` 显示 `No Kext Loaded`、VRAM 仅 7 MB。

1. 安装 [`WhateverXe-Graphics-0.4.6.pkg`](https://github.com/ershixiongdi-spec/G83-Hackintosh/releases/download/drivers/WhateverXe-Graphics-0.4.6.pkg) 并重启（95.4 MB）
2. 安装 [`TGLDmic-HAL-startup-fix.pkg`](https://github.com/ershixiongdi-spec/G83-Hackintosh/releases/download/drivers/TGLDmic-HAL-startup-fix.pkg) 并重启（14.7 KB）

两个包都已随本仓库一起备份（见右侧 Releases 的 `drivers`），上游哪天删仓库也不影响安装。装之前建议核对 SHA256，对得上再装：

| 文件 | 大小 | SHA256 |
| --- | --- | --- |
| `WhateverXe-Graphics-0.4.6.pkg` | 95,417,440 B | `70d5045937c3d34dabf6c5b7faf001bec904f6c64b6c1d4d0d350bea62200933` |
| `TGLDmic-HAL-startup-fix.pkg` | 14,665 B | `0aa031696de18870aca0a9c9e18ab7ab0923dfb0b4e941e723b913e198975f0c` |

macOS 上核对：

```bash
shasum -a 256 WhateverXe-Graphics-0.4.6.pkg TGLDmic-HAL-startup-fix.pkg
```

成功后应显示：`Intel Iris Xe Graphics`、`VRAM 1536 MB`、`Metal 2`。

---

## 注意事项

- **第 ⑤⑥⑦ 步会修改 ESP 分区与 UEFI 启动项**，请确认系统盘为 GPT 且为 UEFI 启动
- **单系统版本会整盘清空**，动手前把要留的文件拷到别的盘
- **双系统优先「先装 macOS 再装 Windows」**，Windows 装完会把启动顺序改回自己，需重跑第 ⑦ 步
- 真实系统 5.1 下必须有 BOM：无 BOM 的 UTF-8 `.ps1` 会被按 ANSI 读，中文乱码、解析报 `string is missing the terminator`
- `.cmd` 启动器必须是 CRLF 行尾，LF 会让 `cmd.exe` 把 `powershell.exe` 切成 `ell.exe`
- 仓库中 EFI 的版权归各上游项目所有，本工具仅提供部署自动化，不含任何 EFI 二进制文件

---

## 更新记录

### 驱动包入库存档 — 2026-12-12

- `WhateverXe-Graphics-0.4.6.pkg`、`TGLDmic-HAL-startup-fix.pkg` 不再只给上游链接，已作为 `drivers` release 附件存进本仓库
- 两个包补上大小与 SHA256，下载后可自行校验
- 起因：上游仓库一旦删 release，装机的人就卡在「装完系统没显卡加速」这一步
### macOS启动安装助手 v1.5.0 — 2026-12-11

- 底栏新增橙色「校验 U 盘」按钮：只读核对文件大小 → chunklist 分块（85 块）→ SHA256，不重写
- 起因：一次拷贝在 444 MB 处中断，FAT32 先落文件长度再落数据，半截文件在资源管理器里看起来完全正常，直到实盘核对才发现少了 399 MB
- 实测：截断 444 MiB 样本 → 「41/85 块不匹配」；完整样本 → 「85 块通过」

### 仓库拆分为两个版本 — 2026-12-11

- 顶层拆成 `双系统版本/` 与 `单系统版本/`，各自完整、下载即用
- 新增 `macOS单系统装机助手.ps1`（v1.0.0）+ `启动macOS单系统盘.cmd`
- 新增 `macOS单系统收尾.sh`（v1.0.0）+ `macOS单系统收尾.command`
- `OpenCore部署助手` 在两个版本目录各放一份，内容一致

### macOS启动安装助手 v1.4.0 — 2026-12-11

- 底栏加蓝色「装机步骤」按钮：从完全关机到第一次进桌面的六步全程，含磁盘工具两个绝对禁区、装完后的启动顺序修复、`RealTimeIsUniversal` 时间修复命令
- 弹窗支持「复制全文」
- 对话框重构成通用函数 `Show-DocDialog`，两个按钮共用，按窗口尺寸自动排布

### macOS系统C盘压缩助手 v1.1.0 — 2026-12-11

- `压缩C盘助手` → `macOS系统C盘压缩助手`，窗口标题后缀「给 macOS 腾出未分配空间」
- 旧文件已从仓库移除

### macOS启动安装助手 v1.3.0 — 2026-12-11

- `恢复盘制作助手` → `macOS启动安装助手`（原名容易被理解成做数据恢复盘）
- 窗口标题后缀改为「启动盘制作 · 磁盘压缩 · 安装准备」

### macOS启动安装助手 v1.2.0 — 2026-12-11

- 安全加固：只收 USB 盘、写前复核总线类型、小于 8 GB 拒写、7 组用例验证

### macOS启动安装助手 v1.1.0 — 2026-12-11

- 加 ④ 磁盘空间区：自动检查 C 盘是否压缩 + 「压缩磁盘…」弹窗

### v1.2.0 — 2026-12-11

- 修复第③步 `SystemSerialNumber` 读不到的问题
- 七步全绿验证

### v1.0.0 — 2026-12-11

- 首版：七步部署、三码生成、ESP 写入、启动项设置

---

## 致谢

- EFI 来自 [xiananliu/g83-11gen-hackintosh-tahoe-efi](https://github.com/xiananliu/g83-11gen-hackintosh-tahoe-efi)
- 引导基于 [OpenCorePkg](https://github.com/acidanthera/OpenCorePkg)
- 显卡驱动 [WhateverGreen](https://github.com/acidanthera/WhateverGreen)

## 许可

工具脚本 MIT。EFI 与 kext 遵循各自上游许可。