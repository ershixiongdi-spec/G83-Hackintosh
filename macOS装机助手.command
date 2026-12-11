#!/bin/bash
# macOS装机助手.command — 双击启动版
# 若提示「无法打开，因为来自身份不明的开发者」，请先在终端执行：
#   chmod +x ~/Desktop/macOS装机助手.command
# 或右键 → 打开 → 仍要打开

cd "$(dirname "$0")" || exit 1

if [ -f "./macOS装机助手.sh" ]; then
    exec bash "./macOS装机助手.sh"
else
    echo "找不到 macOS装机助手.sh，请把两个文件放在同一个文件夹里。"
    read -r _
    exit 1
fi