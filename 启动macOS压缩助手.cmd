@echo off
chcp 936 >nul
title macOS系统C盘压缩助手 v1.1.0
cd /d "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0macOS系统C盘压缩助手.ps1"
if errorlevel 1 pause