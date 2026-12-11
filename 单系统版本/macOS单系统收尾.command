#!/bin/bash
# macOS单系统收尾.command — 双击启动版
# 若提示「无法打开，因为来自身份不明的开发者」，先执行：
#   chmod +x ~/Desktop/macOS单系统收尾.command
#   chmod +x ~/Desktop/macOS单系统收尾.sh
# 或右键 → 打开 → 仍要打开

cd "$(dirname "$0")" || exit 1

if [ -f "./macOS单系统收尾.sh" ]; then
    exec bash "./macOS单系统收尾.sh"
else
    echo "找不到 macOS单系统收尾.sh，请把两个文件放在同一个文件夹里。"
    read -r _
    exit 1
fi