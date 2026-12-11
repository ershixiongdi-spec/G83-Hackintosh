# G83-Hackintosh

**当前版本：v1.1.0** ｜ 构建日期：2026-12-11 ｜ [更新记录](#更新记录)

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

| 文件 | 用途 |
|---|---|
| `启动部署助手.cmd` | **双击运行这个**，会自动以管理员权限启动主程序 |
| `OpenCore部署助手.ps1` | 主程序（PowerShell + WinForms，无需安装任何依赖） |

把两个文件放在同一目录即可。主程序为 UTF-8 with BOM 编码，中文不会乱码。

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

## 装完系统后必做的两件事

不装这两个包，会出现 **桌面纯白、鼠标卡顿、显卡无加速**——`system_profiler SPDisplaysDataType` 显示 `No Kext Loaded`、VRAM 仅 7 MB。

1. 安装 `WhateverXe-Graphics-0.4.6.pkg` 并重启
2. 安装 `TGLDmic-HAL-startup-fix.pkg` 并重启

成功后应显示：`Intel Iris Xe Graphics`、`VRAM 1536 MB`、`Metal 2`。

---

## 注意事项

- **第 ⑤⑥⑦ 步会修改 ESP 分区与 UEFI 启动项**，请确认系统盘为 GPT 且为 UEFI 启动
- 双系统场景下，**先装 macOS 再装 Windows**；Windows 安装完成后会把启动顺序改回指向自己，需要重新执行第 ⑦ 步把 OpenCore 调回第一顺位
- 仓库中 EFI 的版权归各上游项目所有，本工具仅提供部署自动化，不含任何 EFI 二进制文件

---

## 更新记录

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