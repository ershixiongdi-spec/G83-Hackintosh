@echo off
chcp 936 >nul
title macOS启动安装助手 v1.3.0
pushd "%~dp0"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0macOS启动安装助手.ps1"
popd
if errorlevel 1 pause
